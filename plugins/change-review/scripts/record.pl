#!/usr/bin/env perl

# Records the outcome of a review for the hook that watches merges:
#   record.pl passed|failed REVIEW_DIR

use strict;
use warnings;
use FindBin ();
use lib $FindBin::Bin;
use ChangeReview::Git qw(add_review git slashes);

my ($status, $dir) = @ARGV;
die "usage: record.pl passed|failed REVIEW_DIR\n" if ($status // '') !~ /^(?:passed|failed)\z/ || !defined $dir;
$dir = slashes($dir);
open my $in, '<', "$dir/state" or die "$dir is not the folder of a review\n";
my %state = map { /^(\w+)\t(\S+)/ ? ($1 => $2) : () } <$in>;
die "$dir/state is damaged\n" if grep { !$state{$_} } qw(base head tree);
add_review('.', $status, @state{qw(base head tree)});
my $short = substr $state{head}, 0, 10;
my $committed = (git('.', 'rev-parse', "$state{head}^{tree}") // '') =~ /^\Q$state{tree}\E/;
print "Recorded as $status: ",
	$committed ? "commit $short\n" : "the reviewed files on top of commit $short; a commit of exactly these files counts as reviewed\n";
