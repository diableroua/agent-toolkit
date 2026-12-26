#!/usr/bin/env perl

# Hook: after enough merges since the last retro tells Claude, once, that it
# may offer one. It reads a small file and one git log, and never the history.
# Whatever goes wrong, it stays silent and the session goes on.

use strict;
use warnings;
use FindBin ();
use lib $FindBin::Bin;
use AgentRetro::Json qw(decode encode);
use AgentRetro::Project qw(git roots store load keep);

eval {
	my $after = $ENV{CLAUDE_PLUGIN_OPTION_MERGES} // '';
	$after = 10 if $after !~ /^\d+\z/;
	my $data = $ENV{CLAUDE_PLUGIN_DATA};
	exit 0 if !$after || !$data;
	my $call = decode(do { local $/; <STDIN> });
	# An agent has nobody to tell.
	exit 0 if !$call->{cwd} || $call->{agent_id};

	my $root = (roots($call->{cwd}))[0];
	my $file = store($data, $root) . '/state.json';
	my $state = load($file);
	exit 0 if $state->{suggested};
	my $last = $state->{retros} && $state->{retros}[-1];
	my $since = $last ? $last->{until} : $state->{first_seen};
	if (!$since) {
		# Merges count from the day the plugin came to the project.
		keep($file, { %$state, first_seen => time }) if defined git($root, 'rev-parse', '--git-dir');
		exit 0;
	}
	# Merge commits, and pull requests squashed into one commit.
	my $log = git($root, 'log', '--ignore-missing', '--first-parent', "--since=\@$since", '-n', 1000, '--format=%P%x09%s',
		map({ "refs/heads/$_" } qw(main master trunk)), 'refs/remotes/origin/HEAD') // '';
	my $merges = grep { /^\w+ \w/ || /\(#\d+\)$/ } split /\n/, $log;
	exit 0 if $merges < $after;
	keep($file, { %$state, suggested => time });
	print encode({ hookSpecificOutput => { hookEventName => $call->{hook_event_name}, additionalContext =>
		"$merges merges since " . ($last ? 'the last retro' : 'agent-retro was installed')
		. '. When the present piece of work is finished, tell the user in one sentence that /agent-retro:retro can look at how the work with agents went.'
		. ' Do not start it unasked and do not mention it again.' } }), "\n";
};
exit 0;
