#!/usr/bin/env perl

# PreToolUse hook for the Agent tool. The reviewers are independent only while
# the session that wrote the change cannot add a word to their prompts.

use strict;
use warnings;

local $/;
my $input = <STDIN> // '';
exit 0 if $input !~ /change-review:(?:code-reviewer|request-checker)/;
exit 0 if !eval { require JSON::PP; 1 };
my $call = eval { JSON::PP->new->utf8->decode($input) } or exit 0;
my $args = $call->{tool_input};
exit 0 if ref $args ne 'HASH';
my ($agent) = ($args->{subagent_type} // '') =~ /^change-review:(code-reviewer|request-checker)\z/ or exit 0;
my $folder = $agent eq 'code-reviewer' ? 'code' : 'request';
my $prompt = $args->{prompt} // '';
exit 0 if $prompt =~ m{^\s*Material: \S[^\r\n]*[/\\]$folder-\w{8}[/\\]?\s*(?:\nFocus: (?:data and time|user and edges)\s*)?\z};

print JSON::PP->new->utf8->canonical->encode({
	hookSpecificOutput => {
		hookEventName => 'PreToolUse',
		permissionDecision => 'deny',
		permissionDecisionReason => "The prompt of $agent must be the single line that collect.pl printed for it"
			. " (Material: .../$folder-XXXXXXXX), with nothing added: the reviewer works without the author's view."
			. ' Start it again with that line.',
	},
});
