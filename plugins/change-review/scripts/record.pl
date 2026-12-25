#!/usr/bin/env perl

# At the end of a review:
#   record.pl check REVIEW_DIR           did the project change meanwhile?
#   record.pl passed|failed REVIEW_DIR   the outcome, for the hook that watches merges
# A review that changed the project cannot pass. --explained after passed: the
# user knows where the change of the dependencies comes from.

use strict;
use warnings;
use FindBin ();
use lib $FindBin::Bin;
use ChangeReview::Git qw(add_review git lines slashes);
use ChangeReview::Project ();

my $explained = grep { $_ eq '--explained' } @ARGV;
my ($status, $dir) = grep { $_ ne '--explained' } @ARGV;
die "usage: record.pl check|passed|failed REVIEW_DIR [--explained]\n" if ($status // '') !~ /^(?:check|passed|failed)\z/ || !defined $dir;
$dir = slashes($dir);
open my $in, '<', "$dir/state" or die "$dir is not the folder of a review\n";
my %state = map { /^(\w+)\t(.+?)\s*\z/ ? ($1 => $2) : () } <$in>;
die "$dir/state is damaged\n" if grep { !$state{$_} } qw(base head tree);

my $trouble = $status eq 'failed' ? '' : check();
exit($trouble ? 3 : 0) if $status eq 'check';
if ($trouble eq 'damage' || $trouble && !$explained) {
	print "Not recorded as passed.\n";
	exit 3;
}
add_review('.', $status, @state{qw(base head tree)});
my $short = substr $state{head}, 0, 10;
my $committed = (git('.', 'rev-parse', "$state{head}^{tree}") // '') =~ /^\Q$state{tree}\E/;
print "Recorded as $status: ",
	$committed ? "commit $short\n" : "the reviewed files on top of commit $short; a commit of exactly these files counts as reviewed\n";

sub check {
	my ($repo) = lines(git('.', 'rev-parse', '--show-toplevel'));
	my @copies = map { m{([^/]+)\z} ? $1 : () } grep { defined } @state{qw(copy second)};
	my $found = ChangeReview::Project::compare($repo, "$dir.project", @copies);
	if (!$found) {
		print "PROJECT NOT COMPARED: the state before the review is missing.\n";
		return 'unknown';
	}
	my $changed = $found->{dependencies};
	if (@{ $found->{damaged} } || grep { $_ } values %$changed) {
		print "THE REVIEW CHANGED THE PROJECT. These files name a temporary copy, or changed together with such files:\n",
			list(@{ $found->{damaged} }, sort { $changed->{$b} <=> $changed->{$a} || $a cmp $b } keys %$changed);
		print 'Repair the dependencies in the project: ', ChangeReview::Project::repair($repo), "\n" if %$changed;
		print "Look at the source files named above and restore them.\n" if @{ $found->{damaged} };
		return 'damage';
	}
	if (%$changed) {
		print "THE INSTALLED DEPENDENCIES CHANGED during the review. Nothing in them names the review: ask the user whether they installed something meanwhile.\n",
			list(sort keys %$changed), 'If not: ', ChangeReview::Project::repair($repo), "\n";
		return 'unknown';
	}
	print "The review left the project as it was.\n";
	print 'Meanwhile someone edited ', scalar @{ $found->{others} }, " file(s) that this review does not cover:\n", list(@{ $found->{others} })
		if @{ $found->{others} };
	return '';
}

sub list {
	my @names = @_;
	my $more = @names > 30 ? '  and ' . (@names - 30) . " more\n" : '';
	splice @names, 30 if @names > 30;
	return map({ "  $_\n" } @names), $more;
}
