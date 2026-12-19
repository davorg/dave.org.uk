use v5.42;
use utf8;
use File::Spec::Functions qw(catfile);
use File::Temp qw(tempdir);
use FindBin;
use JSON::PP;
use Test::More;
use URI;
use App::Instagram::StaticFeed;

my $fixture_dir = "$FindBin::Bin/fixtures";
my $still = read_file("$fixture_dir/still.jpg");
my $json = JSON::PP->new->utf8;
my @sample = @{$json->decode(read_file("$fixture_dir/graph.json"))->{data}};

sub read_file ($file) {
    open my $handle, '<:raw', $file or die "$file: $!";
    local $/;
    return <$handle>;
}

sub setup () {
    my $dir = tempdir(CLEANUP => 1);
    my %config = (
        account_id   => '1234',
        api_version  => 'v27.0',
        token        => 'offline-fixture-token',
        image_dir    => "$dir/images",
        image_prefix => '/images/instagram',
        data_file    => "$dir/_data/photos.json",
        max_width    => 24,
    );
    return %config;
}

sub fixture_http ($pages, $requests, $overrides = {}) {
    return sub ($url, $headers) {
        push @$requests, [$url, $headers];
        my $uri = URI->new($url);
        if ($uri->host eq 'graph.facebook.com') {
            my %query = $uri->query_form;
            return { success => 0 } unless exists $pages->{$query{after} // ''};
            return { success => 1, content => $json->encode($pages->{$query{after} // ''}) };
        }
        return $overrides->{$url} // { success => 1, content => $still };
    };
}

sub snapshot (%config) {
    my @files = glob("$config{image_dir}/*");
    return {
        metadata => read_file($config{data_file}),
        images => { map { $_ => read_file($_) } @files },
    };
}

sub dimensions ($path) {
    open my $process, '-|', 'identify', '-format', '%wx%h', $path or die $!;
    my $value = <$process>;
    close $process or die 'identify failed';
    return $value;
}

sub post ($i, %override) { return { $sample[$i]->%*, %override } }

subtest 'defaults, opt-in video, cache reuse and caption edits' => sub {
    my %config = setup();
    my @requests;
    my %pages = ('' => { data => \@sample });
    my $http = fixture_http(\%pages, \@requests);
    my $feed = App::Instagram::StaticFeed->new(%config, http => $http);
    is $feed->sync, 9, 'default includes eight images and one carousel';
    my $before = snapshot(%config);
    my $data = $json->decode($before->{metadata});
    is scalar @$data, 9;
    is $data->[0]{caption}, "Café <script>alert(\"x\")</script> & Friends\n#photos", 'caption preserved';
    is $data->[2]{caption}, '', 'missing caption is empty';
    is $data->[0]{id}, $sample[0]{id}, 'ID retains all digits';
    is $data->[0]{image}, "/images/instagram/$sample[0]{id}.jpg", 'uses the local image prefix';
    like $before->{metadata}, qr/"id"\s*:\s*"$sample[0]{id}"/, 'ID is a JSON string';
    unlike $before->{metadata}, qr/cdn\.example|fixture-token|paging/, 'metadata contains only public fields';
    is dimensions(catfile($config{image_dir}, "$data->[0]{id}.jpg")), '24x12', 'resized proportionally';

    my ($graph, @media) = @requests;
    like $graph->[0], qr{\Ahttps://graph.facebook.com/v27\.0/1234/media\?};
    my %query = URI->new($graph->[0])->query_form;
    is $query{fields}, 'id,caption,media_type,media_url,thumbnail_url,permalink,timestamp';
    is_deeply $graph->[1], { Authorization => 'Bearer offline-fixture-token' };
    is scalar @media, 9, 'one still per selected post';
    is_deeply [grep { keys %{$_->[1]} } @media], [], 'media requests carry no credentials';
    ok scalar(grep { $_->[0] eq $sample[4]{thumbnail_url} } @media), 'uses still preview for video-led carousel';
    is_deeply [grep { $_->[0] =~ /\.mp4\z/ } @media], [], 'never requests movie URLs';

    @requests = ();
    is $feed->sync, 9, 'same sample still has nine posts';
    is scalar @requests, 1, 'repeat fetches only metadata';
    is_deeply snapshot(%config), $before, 'repeat produces byte-identical site files';

    $pages{''}{data} = [post(0, caption => "Changed café #photos"), @sample[1..9]];
    @requests = ();
    is $feed->sync, 9;
    is scalar @requests, 1, 'caption edit uses cached images';
    my $updated = $json->decode(read_file($config{data_file}));
    is $updated->[0]{caption}, 'Changed café #photos';

    @requests = ();
    my $opt_in = App::Instagram::StaticFeed->new(
        %config, http => $http, max_width => 100, types => [qw(IMAGE CAROUSEL_ALBUM VIDEO)],
    );
    is $opt_in->sync, 10, 'VIDEO is included when allowed';
    is $requests[1][0], $sample[1]{thumbnail_url}, 'downloads only the video thumbnail';
    is scalar @requests, 2, 'other images are reused';
    is dimensions(catfile($config{image_dir}, "$sample[1]{id}.jpg")), '40x20', 'never upscales';

    @requests = ();
    my $smaller = App::Instagram::StaticFeed->new(%config, http => $http, max_width => 12);
    is $smaller->sync, 9, 'lower width resizes the existing cache';
    is scalar @requests, 1, 'a smaller maximum needs no new image downloads';
    is dimensions(catfile($config{image_dir}, "$sample[0]{id}.jpg")), '12x6', 'cached image now fits';

};

subtest 'pagination filters and deduplicates before applying the limit' => sub {
    my %config = setup();
    my @requests;
    my $cursor = 'after +/=';
    my $video_cover = 'https://cdn.example.test/cover-without-extension';
    my $http = fixture_http({
        '' => {
            data => [$sample[1], post(4, thumbnail_url => undef, media_url => $video_cover), $sample[0]],
            paging => {
                next => 'https://elsewhere.example.test/not-used?access_token=ignored',
                cursors => { after => $cursor },
            },
        },
        $cursor => { data => [@sample[0, 2, 3]] },
    }, \@requests, { $video_cover => { success => 0, headers => { 'content-type' => 'video/mp4' } } });
    my $feed = App::Instagram::StaticFeed->new(%config, http => $http, limit => 2);
    is $feed->sync, 2;
    my $data = $json->decode(read_file($config{data_file}));
    is_deeply [map { $_->{id} } @$data], [$sample[0]{id}, $sample[2]{id}];
    my @graph = grep { URI->new($_->[0])->host eq 'graph.facebook.com' } @requests;
    is scalar @graph, 2, 'uses two Graph requests';
    my %params = URI->new($graph[1][0])->query_form;
    is $params{after}, $cursor, 'follows only the encoded cursor';
    ok !exists $params{access_token}, 'no URL token parameter';
};

subtest 'failure preserves old files and success prunes obsolete IDs' => sub {
    my %config = setup();
    my @requests;
    my %pages = ('' => { data => [@sample[0, 2]] });
    my $http = fixture_http(\%pages, \@requests);
    my $feed = App::Instagram::StaticFeed->new(%config, http => $http);
    is $feed->sync, 2;
    my $old = snapshot(%config);

    my $loop = { next => 'https://example.test/next', cursors => { after => 'loop' } };
    my @bad_pages = (
        [{ data => [] }, qr/empty page/],
        [{ data => {} }, qr/Malformed/],
        [{ data => [{ id => '../../oops' }] }, qr/Malformed/],
        [{ data => [$sample[1]] }, qr/no matching posts/],
        [{ data => [$sample[3]], paging => $loop }, qr/request failed/],
    );
    for my $example (@bad_pages) {
        my ($page, $error) = @$example;
        $pages{''} = $page;
        eval { $feed->sync };
        like $@, $error;
        is_deeply snapshot(%config), $old, 'previous gallery unchanged';
    }
    $pages{loop} = $pages{''};
    eval { $feed->sync };
    like $@, qr/Repeated Instagram pagination cursor/;
    is_deeply snapshot(%config), $old, 'cursor loop leaves gallery unchanged';

    $pages{''} = { data => [@sample[3, 5]] };
    my $processing = 0;
    my $failed = App::Instagram::StaticFeed->new(
        %config, http => $http,
        resize => sub ($input, $path, $width, $id) {
            die "Fixture resize failed\n" if ++$processing == 2;
            open my $out, '>:raw', $path or die $!;
            print {$out} read_file(catfile($config{image_dir}, "$sample[0]{id}.jpg"));
            close $out or die $!;
        },
    );
    eval { $failed->sync };
    like $@, qr/Fixture resize failed/;
    is_deeply snapshot(%config), $old, 'failure after staging one new image leaves gallery intact';
    is_deeply [glob("$config{image_dir}/.instagram-*")], [], 'failed staging directories cleaned up';

    my $bad_image = App::Instagram::StaticFeed->new(
        %config,
        http => fixture_http(\%pages, \@requests, {
            $sample[5]{media_url} => { success => 1, content => "bogus image" },
        }),
    );
    eval { $bad_image->sync };
    like $@, qr/Unsupported still image/;
    is_deeply snapshot(%config), $old, 'invalid media leaves gallery intact';

    my $collision = catfile($config{image_dir}, "$sample[5]{id}.jpg");
    mkdir $collision or die $!;
    eval { $feed->sync };
    like $@, qr/Cannot back up cached image/, 'publishing fails after promoting the first new still';
    rmdir $collision or die $!;
    is_deeply snapshot(%config), $old, 'publication rollback removes the newly promoted still';

    is $feed->sync, 2, 'successful refresh';
    my $after = snapshot(%config);
    is_deeply [sort keys $after->{images}->%*],
        [sort map { catfile($config{image_dir}, "$_->{id}.jpg") } @sample[3, 5]],
        'only referenced IDs remain on disk after success';
};

subtest 'an HTTPS prefix generates a full public image URL' => sub {
    my %config = setup();
    my @requests;
    my $http = fixture_http({ '' => { data => [$sample[0]] } }, \@requests);
    my $feed = App::Instagram::StaticFeed->new(
        %config, http => $http, image_prefix => 'https://images.dave.org.uk/instagram',
    );

    is $feed->sync, 1;
    my $data = $json->decode(read_file($config{data_file}));
    is $data->[0]{image}, "https://images.dave.org.uk/instagram/$sample[0]{id}.jpg";
    ok -f catfile($config{image_dir}, "$sample[0]{id}.jpg"), 'still writes the JPEG to the local output directory';
};

subtest 'invalid configuration is rejected' => sub {
    my %config = setup();
    eval { App::Instagram::StaticFeed->new(%config, types => ['MOVIE']) };
    like $@, qr/Unknown Instagram media type/;
    eval { App::Instagram::StaticFeed->new(%config, limit => 0) };
    like $@, qr/Invalid post limit/;
    eval { App::Instagram::StaticFeed->new(%config, max_width => 0) };
    like $@, qr/Invalid maximum image width/;
    for my $prefix ('http://images.example.test', '//images.example.test',
                    'https://user@images.example.test', 'https://images.example.test?query',
                    'https://images.example.test#fragment') {
        eval { App::Instagram::StaticFeed->new(%config, image_prefix => $prefix) };
        like $@, qr/public image prefix/, "rejects $prefix";
    }
};

done_testing;
