#!/usr/bin/env perl

# Stop hook. When the work on a branch has ended a stage, and the turn ends
# while the next one was neither begun nor offered, it reminds Claude, once for
# a stage and branch. Silent when the message asks the user something, when
# agents are still at work, when files are not committed or the ledger is not
# through, and on the default branch. After an interruption by the user Claude
# Code does not run it. Its own errors stop nothing.

use strict;
use warnings;
no warnings 'once';
use FindBin ();
use lib $FindBin::Bin;

local $SIG{__WARN__} = sub { };
eval { main(); 1 };
exit 0;

sub main {
	require JSON::PP;
	require StageLink::Branch;
	require StageLink::Settings;
	require StageLink::Text;
	my $call = JSON::PP->new->utf8->decode(do { local $/; <STDIN> });
	return if $call->{stop_hook_active} || $call->{agent_id} || @{ $call->{background_tasks} || [] };
	my $message = $call->{last_assistant_message} // return;
	# Question marks of other scripts too.
	return if $message =~ /[?\x{FF1F}\x{061F}\x{037E}]/;
	my $settings = StageLink::Settings::on(StageLink::Text::project_dir($call)) or return;
	my $cwd = $call->{cwd} // '.';
	utf8::encode($cwd);
	my $repo = StageLink::Branch::open_repo($cwd) or return;
	my ($dir, $branch) = @$repo{qw(dir branch)};
	return if $branch eq '' || $branch eq $repo->{default};
	my $tip = StageLink::Branch::git($dir, 'rev-parse', 'HEAD') // return;
	my $look = StageLink::Branch::look($repo, $branch, $tip, $repo->{default});
	return if !$look->{commits} || $look->{unfinished};
	my $next = StageLink::Branch::next_stage($look, $settings->{on});
	return if !$next || $look->{begun}{ $next->{id} };
	return if grep { $_->{what} eq 'reminded' && $_->{branch} eq $branch && $_->{stage} eq $next->{id} } StageLink::Branch::notes($repo);
	return if grep { index($message, $_) >= 0 } StageLink::Stages::skills($next);
	return if StageLink::Branch::git($dir, 'status', '--porcelain');
	StageLink::Branch::note($repo, $call->{session_id}, $tip, $next->{id}, 'reminded');
	my $skill = (StageLink::Stages::skills($next))[0];
	StageLink::Text::say($call, "stage-link: the turn ends, and the next stage of branch $branch, $next->{id} ($skill), was neither begun nor offered. It begins now. Only if the user has said to stop here, one sentence names it instead.");
}
