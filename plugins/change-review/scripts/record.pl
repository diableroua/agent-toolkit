#!/usr/bin/env perl

# Records the outcome of a review for the hook that watches merges:
#   record.pl passed|failed REVIEW_DIR

use strict;
use warnings;
use FindBin ();
use lib $FindBin::Bin;
use ChangeReview::Git qw(add_review native slashes);

my ($status, $dir) = @ARGV;
die "usage: record.pl passed|failed REVIEW_DIR\n" if ($status // '') !~ /^(?:passed|failed)\z/ || !defined $dir;
$dir = slashes($dir);
open my $in, '<', "$dir/state" or die "$dir is not the folder of a review\n";
my %state = map { /^(\w+)\t(\S+)/ ? ($1 => $2) : () } <$in>;
die "$dir/state is damaged\n" if grep { !$state{$_} } qw(base head tree);
my $file = add_review('.', $status, @state{qw(base head tree)});
print "Recorded as $status: ", substr($state{head}, 0, 10), " in ", native($file), "\n";
