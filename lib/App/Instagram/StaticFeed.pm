use v5.42;
use feature 'class';
no warnings 'experimental::class';

class App::Instagram::StaticFeed {
    use Fcntl qw(LOCK_EX);
    use File::Basename qw(dirname);
    use File::Compare qw(compare);
    use File::Path qw(make_path);
    use File::Spec::Functions qw(catfile);
    use File::Temp ();
    use HTTP::Tiny;
    use Image::Size qw(imgsize);
    use JSON::PP;
    use URI;

    field $account_id :param;
    field $api_version :param;
    field $token :param;
    field $image_dir :param;
    field $data_file :param;
    field $image_prefix :param;
    field $max_width :param = 960;
    field $limit :param = 30;
    field $types :param = [qw(IMAGE CAROUSEL_ALBUM)];
    field $http :param = undef;
    field $resize :param = undef;
    field %allowed;
    field $json = JSON::PP->new->utf8->canonical->pretty;

    ADJUST {
        die "Invalid Instagram account ID\n" unless $account_id =~ /\A[0-9]+\z/;
        die "Invalid Graph API version\n" unless $api_version =~ /\Av[0-9]+\.[0-9]+\z/;
        die "An Instagram access token is required\n" unless $token =~ /\A[!-~]+\z/;
        die "Invalid maximum image width\n" unless $max_width =~ /\A[1-9][0-9]*\z/;
        die "Invalid post limit\n" unless $limit =~ /\A[1-9][0-9]*\z/;
        if (!_text($image_prefix) || $image_prefix !~ m{\A(?:/[a-zA-Z0-9_-]+)+\z}) {
            die "Use a root-relative path or an HTTPS URL without a query or fragment for the public image prefix\n"
                unless _https($image_prefix) && $image_prefix !~ /[?#]/;
            $image_prefix =~ s{/+\z}{};
        }
        my %valid = map { $_ => 1 } qw(IMAGE CAROUSEL_ALBUM VIDEO);
        die "Supply a list of Instagram media types\n" unless ref $types eq 'ARRAY' && @$types;
        for my $type (@$types) {
            die "Unknown Instagram media type\n" unless $valid{$type};
            $allowed{$type} = 1;
        }
        $http //= \&_get;
        $resize //= \&_resize;
    }

    method sync {
        my $data_dir = dirname($data_file);
        make_path($data_dir);

        # Serialise syncs sharing this data directory without adding a lock file to the site.
        open my $lock, '<', $data_dir or die "Cannot open gallery data directory: $!\n";
        flock $lock, LOCK_EX or die "Cannot lock gallery data directory: $!\n";

        my @posts;
        my (%seen, %cursors, %new_images);
        my $after;
        my $image_stage;
        # The media edge pages through recent posts in feed order.
        PAGE: while (1) {
            my $page = $self->_page($after);
            for my $item (@{$page->{data}}) {
                die "Malformed Instagram media record\n"
                    unless ref $item eq 'HASH' && _media_id($item->{id})
                        && _text($item->{media_type}) && length $item->{media_type};
                my $id = "$item->{id}";
                next if $seen{$id}++ || !$allowed{$item->{media_type}};

                my $post = $self->_post($item, $id);
                my $filename = "$id.jpg";
                my $cached = catfile($image_dir, $filename);

                my $cached_width = _jpeg_width($cached);
                if (!$cached_width || $cached_width > $max_width) {
                    my $still = $cached_width ? _read($cached) : $self->_still($item, $id);
                    next unless defined $still;
                    # Stage on the destination filesystem so publishing can use rename.
                    make_path($image_dir);
                    $image_stage //= File::Temp->newdir('.instagram-XXXXXX', DIR => $image_dir);
                    my $target = catfile($image_stage, $filename);
                    $resize->($still, $target, $max_width, $id);
                    my $width = _jpeg_width($target);
                    die "Image processing produced an invalid still for Instagram post $id\n"
                        unless $width && $width <= $max_width;
                    $new_images{$filename} = $target;
                }
                push @posts, $post;
                last PAGE if @posts == $limit;
            }
            my $paging = $page->{paging};
            last unless defined $paging && exists $paging->{next};
            die "Invalid Instagram pagination cursor\n"
                unless _text($paging->{next}) && length $paging->{next}
                    && ref $paging->{cursors} eq 'HASH' && _text($paging->{cursors}{after})
                    && length $paging->{cursors}{after};
            $after = $paging->{cursors}{after};
            die "Repeated Instagram pagination cursor\n" if $cursors{$after}++;
        }
        die "Instagram returned no matching posts with still images\n" unless @posts;
        my $data_stage = File::Temp->newdir('.instagram-XXXXXX', DIR => $data_dir);
        my $next_data = catfile($data_stage, 'photos.json');
        _write($next_data, $json->encode(\@posts));
        $image_stage //= File::Temp->newdir('.instagram-XXXXXX', DIR => $image_dir);
        my %keep = map { ($_->{id} . ".jpg", 1) } @posts;
        $self->_publish($next_data, $data_stage, $image_stage, \%new_images, \%keep);
        return scalar @posts;
    }

    method _page ($after) {
        my $url = URI->new("https://graph.facebook.com/$api_version/$account_id/media");
        $url->query_form(
            fields => 'id,caption,media_type,media_url,thumbnail_url,permalink,timestamp',
            limit  => 50,
            (defined $after ? (after => $after) : ()),
        );
        my $response = $http->("$url", { Authorization => "Bearer $token" });
        die "Instagram Graph API request failed" . _status($response) . "\n"
            unless $response->{success};
        my $page = eval { $json->decode($response->{content}) };
        die "Malformed Instagram Graph API response\n"
            unless ref $page eq 'HASH' && !exists $page->{error} && ref $page->{data} eq 'ARRAY'
                && (!exists $page->{paging} || ref $page->{paging} eq 'HASH');
        die "Instagram Graph API returned an empty page\n" unless @{$page->{data}};
        return $page;
    }

    method _post ($item, $id) {
        my $type = $item->{media_type};
        die "Invalid metadata for Instagram post $id\n"
            unless _https($item->{permalink}) && _text($item->{timestamp})
                && $item->{timestamp} =~ /\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:Z|[+-]\d\d:?\d\d)\z/
                && (!defined $item->{caption} || _text($item->{caption}));
        return {
            id        => $id,
            caption   => $item->{caption} // '',
            timestamp => $item->{timestamp},
            type      => $type,
            permalink => $item->{permalink},
            image     => "$image_prefix/$id.jpg",
        };
    }

    method _still ($item, $id) {
        my $type = $item->{media_type};
        my $url = $type eq 'VIDEO' ? $item->{thumbnail_url} : $item->{media_url};
        return if $type eq 'VIDEO' && !defined $url;
        if ($type eq 'CAROUSEL_ALBUM') {
            $url = $item->{thumbnail_url} || $url;
            return unless defined $url;
            return if _https($url) && URI->new($url)->path =~ /\.(?:mp4|mov|webm|m4v)\z/i;
        }
        die "Invalid still URL for Instagram post $id\n" unless _https($url);
        my $response = $http->($url, {});
        my $content_type = $response->{headers}{'content-type'} // '';
        return if $type eq 'CAROUSEL_ALBUM' && $content_type =~ m{\Avideo/}i;
        die "Still download failed for Instagram post $id" . _status($response) . "\n"
            unless $response->{success};
        my $format = _image_format($response->{content});
        die "Unsupported still image for Instagram post $id\n" unless defined $format;
        return $response->{content};
    }

    method _publish ($next_data, $data_stage, $image_stage, $new_images, $keep) {
        opendir my $dir, $image_dir or die "Cannot read Instagram image cache: $!\n";
        my @stale = sort grep { /\A[0-9]+\.jpg\z/ && !$keep->{$_} } readdir $dir;
        closedir $dir;

        my @undo;
        my $ok = eval {
            for my $name (sort keys %$new_images) {
                my $destination = catfile($image_dir, $name);
                if (-e $destination || -l $destination) {
                    my $backup = catfile($image_stage, "old-$name");
                    link $destination, $backup or die "Cannot back up cached image: $!\n";
                    _move($new_images->{$name}, $destination);
                    push @undo, sub { _move($backup, $destination) };
                } else {
                    _move($new_images->{$name}, $destination);
                    push @undo, sub { unlink $destination or die "Cannot undo published image: $!\n" };
                }
            }

            if (-e $data_file) {
                my $comparison = compare($next_data, $data_file);
                die "Cannot compare gallery metadata: $!\n" if $comparison < 0;
                if ($comparison != 0) {
                    my $backup = catfile($data_stage, 'previous.json');
                    link $data_file, $backup or die "Cannot back up gallery metadata: $!\n";
                    _move($next_data, $data_file);
                    push @undo, sub { _move($backup, $data_file) };
                }
            } else {
                _move($next_data, $data_file);
                push @undo, sub { unlink $data_file or die "Cannot undo published metadata: $!\n" };
            }

            for my $name (@stale) {
                my $previous = catfile($image_dir, $name);
                next unless -f $previous || -l $previous;
                my $backup = catfile($image_stage, "old-$name");
                _move($previous, $backup);
                push @undo, sub { _move($backup, $previous) };
            }
            1;
        };
        return if $ok;

        my $error = $@;
        for my $undo (reverse @undo) {
            next if eval { $undo->(); 1 };
            $error .= $@;
            # Retain backups for manual recovery if the filesystem refuses a rollback.
            $image_stage->unlink_on_destroy(0);
            $data_stage->unlink_on_destroy(0);
        }
        die $error;
    }

    sub _text ($value) { return defined $value && !ref $value }
    sub _media_id ($value) { return _text($value) && $value =~ /\A[0-9]+\z/ }

    sub _https ($value) {
        return 0 unless _text($value) && $value =~ m{\Ahttps://[^\s]+\z}i;
        my $url = URI->new($value);
        return $url->host && !defined $url->userinfo;
    }

    sub _get ($url, $headers) {
        my $is_graph = exists $headers->{Authorization};
        my $client = HTTP::Tiny->new(
            verify_SSL   => 1,
            max_redirect => 0,
            timeout      => 30,
            max_size     => 25 * 1024 * 1024,
        );
        return $client->get($url, { headers => $headers }) if $is_graph;

        my ($content, $blocked) = ('', undef);
        my $response = $client->get($url, {
            headers => $headers,
            data_callback => sub ($chunk, $response) {
                my $type = $response->{headers}{'content-type'} // '';
                if ($type !~ m{\Aimage/(?:jpe?g|png|webp|gif)(?:;|\z)}i) {
                    $blocked = $type;
                    die "Media host did not send a supported image\n";
                }
                my $before = length $content;
                $content .= $chunk;
                if ($before < 12 && length($content) >= 12 && !defined _image_format($content)) {
                    die "Media host did not send supported image bytes\n";
                }
                die "Instagram still exceeds download size limit\n" if length($content) > 25 * 1024 * 1024;
            },
        });
        $response->{headers}{'content-type'} = $blocked if defined $blocked;
        $response->{content} = $content if $response->{success};
        return $response;
    }

    sub _status ($response) {
        my $status = $response->{status};
        return _text($status) && $status =~ /\A[0-9]{3}\z/ ? " (HTTP $status)" : '';
    }

    sub _jpeg_width ($file) {
        return unless -f $file && !-l $file;
        open my $fh, '<:raw', $file or die "Cannot read cached image $file: $!\n";
        my ($width, $height, $format) = imgsize($fh);
        return $width if $width && $height && $format eq 'JPG';
        return;
    }

    sub _image_format ($bytes) {
        return unless defined $bytes;
        return 'jpeg' if $bytes =~ /\A\xff\xd8\xff/;
        return 'png'  if $bytes =~ /\A\x89PNG\r\n\x1a\n/;
        return 'webp' if $bytes =~ /\ARIFF.{4}WEBP/s;
        return 'gif'  if $bytes =~ /\AGIF8[79]a/;
        return;
    }

    sub _resize ($bytes, $target, $width, $id) {
        my $format = _image_format($bytes);
        my $input = "$target.input";
        _write($input, $bytes);
        my $result = system(
            _magick(), '-regard-warnings', '-limit', 'memory', '128MiB',
            '-limit', 'map', '256MiB', '-limit', 'disk', '0',
            "${format}:${input}[0]", '-auto-orient', '-resize', "${width}x>",
            '-background', 'white', '-alpha', 'remove', '-strip',
            '-quality', '85', "jpeg:$target",
        );
        die "Image processing failed for Instagram post $id\n" if $result != 0;
    }

    sub _magick () {
        for my $dir (File::Spec->path) {
            return 'magick' if -f catfile($dir, 'magick') && -x _;
        }
        return 'convert'; # ImageMagick 6
    }

    sub _read ($path) {
        open my $fh, '<:raw', $path or die "Cannot read $path: $!\n";
        local $/;
        return <$fh>;
    }

    sub _write ($path, $bytes) {
        open my $fh, '>:raw', $path or die "Cannot open $path: $!\n";
        print {$fh} $bytes or die "Cannot write $path: $!\n";
        close $fh or die "Cannot close $path: $!\n";
    }

    sub _move ($from, $to) {
        rename $from, $to or die "Cannot move $from to $to: $!\n";
    }
}
