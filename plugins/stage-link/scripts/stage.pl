#!/usr/bin/env perl

# For Claude, in the folder of the branch:
#   stage.pl status                      where the branch stands
#   stage.pl leave-out STAGE "reason"    leaves a stage out; the hook asks the user before it runs
#   stage.pl decline NAME...             the user does not want these plugins here

use strict;
use warnings;
use FindBin ();
use lib $FindBin::Bin;
use StageLink::Branch ();
use StageLink::Settings ();
use StageLink::Stages ();
use StageLink::Text ();

my ($do, @args) = @ARGV;
$do //= '';
my $usage = "usage: stage.pl status | leave-out STAGE \"reason\" | decline NAME...\n";
my $repo = StageLink::Branch::open_repo('.') or die "Not in a git repository.\n";
my $tip = StageLink::Branch::git('.', 'rev-parse', '--verify', '--quiet', 'HEAD^{commit}') // '';

if ($do eq 'status') {
	# The session may have started in the main checkout: a worktree need not have settings of its own.
	my ($settings) = grep { defined } map { StageLink::Settings::on($_) } $repo->{top}, $repo->{common} =~ m{(.+)/\.git\z};
	die "This project is not developed by the process.\n" if !$settings;
	my $look = StageLink::Branch::look($repo, $repo->{branch}, $tip, $repo->{default});
	print StageLink::Branch::describe($repo, $repo->{branch}, $look, $settings->{on}), "\n";
}
elsif ($do eq 'leave-out') {
	my ($stage, @reason) = @args;
	my @known = map { $_->{id} } grep { $_->{needed} ne 'milestone' && $_->{id} ne 'merge' } @StageLink::Stages::LIST;
	die "The stages are: @known\n" if !grep { $_ eq ($stage // '') } @known;
	die "Say why: $usage" if "@reason" !~ /\w/;
	StageLink::Branch::note($repo, $ENV{CLAUDE_CODE_SESSION_ID}, $tip, $stage, 'left out', "@reason");
	print "$stage is left out of $repo->{branch}: @reason\n";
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
