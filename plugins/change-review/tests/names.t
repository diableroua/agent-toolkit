use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use File::Temp ();
use Test::More;
use Sandbox;
use ChangeReview::Copy ();
use ChangeReview::Git ();

# The temporary folder may have two names: C:/Users/RUNNER~1 stands for a long
# one, macOS keeps /tmp in /private/tmp. The copies must hold there as well.

my $tmp = File::Temp->newdir;
my $home = ChangeReview::Git::native("$tmp");
mkdir "$home/a long folder name";
my %name = ('a link' => "$home/alias");
ChangeReview::Copy::make_links("$home/setup", ["$home/alias", "$home/a long folder name"]);
if ($ChangeReview::Copy::WINDOWS) {
	chomp(my $short = `cygpath -m -s '$home/a long folder name'`);
	$name{'a short name'} = $short if $short =~ /~/;
}
for my $kind (sort keys %name) {
	ok(-d $name{$kind}, "the temporary folder has $kind") or next;
	local $ENV{TMPDIR} = $name{$kind};
	my $said = `"$^X" "$FindBin::Bin/dependencies.t" 2>&1`;
	is($?, 0, "the dependencies of the copies hold with $kind") or diag $said;
}
done_testing();
