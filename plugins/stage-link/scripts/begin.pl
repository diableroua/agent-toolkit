#!/usr/bin/env perl

# PostToolUse hook for Skill, and UserPromptExpansion for a skill that the user
# types. When a stage of the process begins, it notes this and tells Claude what
# holds for the stage in this project and which stage comes next. Its own errors
# stop nothing.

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
	require StageLink::Stages;
	my $call = JSON::PP->new->utf8->decode(do { local $/; <STDIN> });
	my $name = $call->{tool_input}{skill} // $call->{command_name} // return;
	my $stage = StageLink::Stages::of_skill($name) or return;
	require StageLink::Branch;
	require StageLink::Settings;
	require StageLink::Text;
	my $settings = StageLink::Settings::on(StageLink::Text::project_dir($call)) or return;
	my $cwd = $call->{cwd} // '.';
	utf8::encode($cwd);
	my $repo = StageLink::Branch::open_repo($cwd) or return;
	my ($id, $on) = ($stage->{id}, $settings->{on});
	my $tip = StageLink::Branch::git($repo->{dir}, 'rev-parse', '--verify', '--quiet', 'HEAD^{commit}') // '';
	StageLink::Branch::note($repo, $call->{session_id}, $tip, $id, 'begun');

	if ($call->{agent_id}) {
		StageLink::Text::say($call, "stage-link: $stage->{agent}") if $stage->{agent};
		return;
	}
	my @lines = StageLink::Stages::lines($stage, $on) or return;
	my $state = '';
	if (grep { /\{state\}/ } @lines) {
		my $look = StageLink::Branch::look($repo, $repo->{branch}, $tip, $repo->{default});
		$state = StageLink::Branch::describe($repo, $repo->{branch}, $look, $on);
		my @open = StageLink::Branch::missing($look, $on);
		$state .= ' Before the menu come the open stages (' . join(', ', map { (StageLink::Stages::skills($_))[0] } @open) . '), or the user agrees to leave them out: ' . StageLink::Text::ask() . '.' if @open;
	}
	push @lines, StageLink::Text::plugins($repo, $settings) if $id eq 'design';
	my %value = (default => $repo->{default}, small => StageLink::Stages::small(), ask => StageLink::Text::ask(), state => $state);
	s/\{(default|small|ask|state)\}/$value{$1}/g for @lines;
	StageLink::Text::say($call, join "\n- ", "stage-link, the process of this project: " . StageLink::Stages::order($id) . ". What holds here:", @lines);
}
