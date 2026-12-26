#!/usr/bin/env perl

# PreToolUse hook for the Agent tool. The agents of this plugin are independent
# only while the session that did the work cannot add a word to their prompts.

use strict;
use warnings;
use FindBin ();
use lib $FindBin::Bin;
use SpecSync::Json qw(decode encode);
use SpecSync::Run qw(prompt_shape);

local $/;
my $input = <STDIN> // '';
exit 0 if $input !~ /spec-sync:/;
my $call = eval { decode($input) } or exit 0;
my $args = $call->{tool_input};
exit 0 if ref $args ne 'HASH';
# Another marketplace can have a plugin with this name and agents of its own.
my ($agent) = ($args->{subagent_type} // '') =~ /^spec-sync:(requirements-writer|requirement-checker|surplus-finder|refuter)\z/ or exit 0;
my @fine = prompt_shape($agent, $args->{prompt} // '');
exit 0 if @fine;

print encode({
	hookSpecificOutput => {
		hookEventName => 'PreToolUse',
		permissionDecision => 'deny',
		permissionDecisionReason => "The prompt of $agent must be exactly the lines that gather.pl or next.pl printed for it, with nothing added:"
			. ' the agent works without the view of this session. Start it again with those lines.',
	},
});
