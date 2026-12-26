#!/usr/bin/env perl

# Hook: after enough merges since the last retro tells Claude, once, that it
# may offer one. It reads a few small files and one git log, never the history.
# It only creates files of its own, so it can take nothing from a retro that is
# being saved. Whatever goes wrong, it stays silent and the session goes on.

use strict;
use warnings;
use FindBin ();
use lib $FindBin::Bin;
use AgentRetro::Json qw(decode encode);
use AgentRetro::Project qw(git roots tips store load keep create retros);

local $SIG{__WARN__} = sub { };
eval {
	my $after = $ENV{CLAUDE_PLUGIN_OPTION_MERGES} // '';
	$after = 10 if $after !~ /^\d+\z/;
	my $data = $ENV{CLAUDE_PLUGIN_DATA};
	exit 0 if !$after || !$data;
	my $call = decode(do { local $/; <STDIN> });
	# An agent has nobody to tell.
	exit 0 if !$call->{cwd} || $call->{agent_id};

	my $root = (roots($call->{cwd}))[0];
	my $store = store($data, $root);
	my $last = (retros($store))[-1];
	# Without a retro merges count from the day the plugin came to the project.
	my $from = $last // load("$store/first-seen.json");
	# A broken file is replaced, in one step and like a missing one.
	if (!$from->{until}) {
		keep("$store/first-seen.json", { until => time, tips => [tips($root)] }) if defined git($root, 'rev-parse', '--git-dir');
		exit 0;
	}
	my $mark = "$store/suggested-$from->{until}";
	exit 0 if -e $mark;
	# Merge commits, and pull requests squashed into one commit. The time alone
	# would count those of its own second again.
	my $log = git($root, 'log', '--ignore-missing', '--first-parent', "--since=\@$from->{until}", '-n', 1000, '--format=%P%x09%s',
		@AgentRetro::Project::BRANCHES, '--not', @{ $from->{tips} || [] }) // '';
	my $merges = grep { /^\w+ \w/ || /\(#\d+\)$/ } split /\n/, $log;
	exit 0 if $merges < $after || !create($mark, '');
	print encode({ hookSpecificOutput => { hookEventName => $call->{hook_event_name}, additionalContext =>
		"$merges merges since " . ($last ? 'the last retro' : 'agent-retro was installed')
		. '. When the present piece of work is finished, tell the user in one sentence that /agent-retro:retro can look at how the work with agents went.'
		. ' Do not start it unasked and do not mention it again.' } }), "\n";
};
exit 0;
