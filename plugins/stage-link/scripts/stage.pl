#!/usr/bin/env perl

# For Claude, in the folder of the branch:
#   stage.pl status                      where the branch stands
#   stage.pl leave-out STAGE LINES "reason"
#                                        leaves a stage out while the branch has at most
#                                        LINES changed lines; the hook asks the user first
#   stage.pl decline NAME...             the user does not want these plugins here

use strict;
use warnings;
BEGIN { unshift @INC, $0 =~ m{(.*)[/\\]} ? $1 : '.' }
use StageLink::Settings ();
use StageLink::Branch ();
use StageLink::Stages ();

my ($do, @args) = @ARGV;
$do //= '';
my $usage = "usage: stage.pl status | leave-out STAGE LINES \"reason\" | decline NAME...\n";
my $repo = StageLink::Branch::open_repo('.') or die "Not in a git repository.\n";
my $tip = StageLink::Branch::git('.', 'rev-parse', '--verify', '--quiet', 'HEAD^{commit}') // '';

if ($do eq 'status') {
	my $settings = StageLink::Settings::of($repo->{top}) or die "This project is not developed by the process.\n";
	my $look = StageLink::Branch::look($repo, $repo->{branch}, $tip, $repo->{default});
	print StageLink::Branch::describe($repo, $repo->{branch}, $look, $settings->{on}), "\n";
	my %asked;
	for (StageLink::Branch::notes($repo)) {
		if ($_->{what} eq 'offered') { $asked{ $_->{text} } //= 1 }
		elsif ($_->{what} eq 'declined') { $asked{ $_->{text} } = 0 }
	}
	my @open = grep { $asked{$_} && !$settings->{on}{$_} && $_ ne 'rivals' } sort keys %asked;
	print "Offered, without an answer: @open.\n" if @open;
}
elsif ($do eq 'leave-out') {
	my ($stage, $lines, @reason) = @args;
	my @known = map { $_->{id} } grep { $_->{needed} ne 'milestone' && $_->{id} ne 'merge' } @StageLink::Stages::LIST;
	die "The stages are: @known\n" if !grep { $_ eq ($stage // '') } @known;
	die "Say up to how many lines, and why: $usage" if ($lines // '') !~ /^\d+\z/ || "@reason" !~ /\w/;
	StageLink::Branch::note($repo, $ENV{CLAUDE_CODE_SESSION_ID}, $tip, $stage, 'left out', "up to $lines lines: @reason");
	print "$stage is left out of ", $repo->{branch} eq $repo->{default} ? "the next branch made from $repo->{default}" : $repo->{branch}, ", up to $lines changed lines: @reason\n";
}
elsif ($do eq 'decline' && @args) {
	my %known = map { $_ => 1 } 'rivals', StageLink::Stages::plugins();
	for my $name (@args) {
		die "Not a plugin of the process: $name\n" if !$known{$name};
		StageLink::Branch::note($repo, $ENV{CLAUDE_CODE_SESSION_ID}, '', '-', 'declined', $name);
	}
	print "Kept: the user is not asked about @args again.\n";
}
else { die $usage }
