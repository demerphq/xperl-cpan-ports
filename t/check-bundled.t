use strict;
use warnings;

use Cwd qw(abs_path getcwd);
use Digest::SHA qw(sha256_hex);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use JSON::PP;
use Test::More;

my @includes = map { '-I' . abs_path($_) } grep { !ref && -d } @INC;
my $root = tempdir(CLEANUP => 1);
my $core = "$root/core";
my $ports = "$root/ports";
my $entry = "$ports/data/00/AUTHOR/Fixture";
make_path("$core/Porting", "$core/cpan/Fixture", "$entry/patches");

write_file("$core/patchlevel.h", <<'HEADER');
#define PERL_REVISION 5 /* age */
#define PERL_VERSION 45 /* epoch */
#define PERL_SUBVERSION 5 /* generation */
HEADER
write_file("$core/Porting/Maintainers.pl", <<'MAINTAINERS');
package Maintainers;
our %Modules = (Fixture => {
    DISTRIBUTION => 'AUTHOR/Fixture-1.00.tar.gz',
    FILES => 'cpan/Fixture',
});
1;
MAINTAINERS

my $patch = <<'PATCH';
--- a/value.txt
+++ b/value.txt
@@ -1 +1 @@
-before
+after
PATCH
write_file("$entry/patches/fix.patch", $patch);
my $index = {
    schema => 1,
    distribution => 'Fixture',
    releases => [{
        version => '1.00',
        cpan_path => 'A/AU/AUTHOR/Fixture-1.00.tar.gz',
        patch_sets => [{
            id => 'fix',
            xperl => {min_inclusive => 'v5.45.5', max_exclusive => 'v5.46.0'},
            patches => [{path => 'patches/fix.patch', sha256 => sha256_hex($patch)}],
        }],
    }],
};
my $json = JSON::PP->new->canonical;
write_file("$entry/index.json", $json->encode($index));

write_file("$core/cpan/Fixture/value.txt", "before\n");
is(run_checker(), 1, 'an applicable patch missing from core is rejected');

write_file("$core/cpan/Fixture/value.txt", "after\n");
is(run_checker(), 0, 'the applied patch agrees with the registry');

my $original_directory = getcwd();
chdir $FindBin::Bin or die $!;
is(run_checker(), 0, 'invocation from a Git subdirectory uses patch-root paths');
chdir $original_directory or die $!;

write_file("$entry/patches/fix.patch", "$patch\n");
isnt(run_checker(), 0, 'a changed patch with a stale digest is rejected');
write_file("$entry/patches/fix.patch", $patch);

write_file("$core/cpan/Fixture/value.txt", "before\n");
is(run_checker('--xperl-version', 'v5.46.0'), 0,
    'the exclusive upper version bound does not select the patch');

$index->{releases}[0]{cpan_path} =~ s/1\.00/1.01/;
write_file("$entry/index.json", $json->encode($index));
is(run_checker(), 0, 'a different imported archive does not select the patch');

my $first = $patch;
$first =~ s/after/middle/;
my $second = $patch;
$second =~ s/before/middle/;
write_file("$entry/patches/fix.patch", $first);
write_file("$entry/patches/second.patch", $second);
$index->{releases}[0]{cpan_path} =~ s/1\.01/1.00/;
$index->{releases}[0]{patch_sets}[0]{patches} = [
    {path => 'patches/fix.patch', sha256 => sha256_hex($first)},
    {path => 'patches/second.patch', sha256 => sha256_hex($second)},
];
write_file("$entry/index.json", $json->encode($index));
write_file("$core/cpan/Fixture/value.txt", "after\n");
is(run_checker(), 0, 'overlapping patches are reversed in series order');

open my $unchanged, '<', "$core/cpan/Fixture/value.txt" or die $!;
is(do { local $/; <$unchanged> }, "after\n", 'checking does not change core files');
close $unchanged;

my $rename = <<'RENAME';
diff --git a/old.txt b/new.txt
similarity index 100%
rename from old.txt
rename to new.txt
RENAME
write_file("$entry/patches/rename.patch", $rename);
$index->{releases}[0]{patch_sets}[0]{patches} = [
    {path => 'patches/rename.patch', sha256 => sha256_hex($rename)},
];
write_file("$entry/index.json", $json->encode($index));
write_file("$core/cpan/Fixture/new.txt", "renamed\n");
is(run_checker(), 0, 'a completed rename is verified');
write_file("$core/cpan/Fixture/old.txt", "unexpected\n");
isnt(run_checker(), 0, 'a leftover rename source prevents agreement');

make_path("$root/empty-registry");
isnt(run_checker('--ports', "$root/empty-registry"), 0,
    'a missing registry data directory is rejected');

done_testing;

sub run_checker {
    my @extra = @_;
    my $program = abs_path("$FindBin::Bin/../bin/check-bundled");
    open my $output, '-|', $^X, @includes, $program,
        '--core', $core, '--ports', $ports, @extra
        or die "Cannot start checker: $!";
    my $text = do { local $/; <$output> };
    close $output;
    my $status = $?;
    return $status & 127 ? 128 + ($status & 127) : $status >> 8;
}

sub write_file {
    my ($path, $text) = @_;
    open my $fh, '>:raw', $path or die "Cannot write $path: $!";
    print {$fh} $text;
    close $fh or die "Cannot close $path: $!";
}
