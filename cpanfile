requires 'perl', '5.042';
requires 'Getopt::Long';
requires 'HTTP::Tiny', '0.090';
requires 'Image::Size';
requires 'IO::Socket::SSL', '2.079';
requires 'JSON::PP';
requires 'URI';

on test => sub {
    requires 'Test::More';
};
