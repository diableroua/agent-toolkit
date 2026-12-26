#!/usr/bin/env perl

# PreToolUse hook for the Read tool, started only for paths in the data folder
# of this plugin. It lies outside the project, so Claude Code would ask about
# every part. The agents of this plugin may read their run, the
# requirements-writer only the intent, and the main session the runs of the
# project it works in.

use strict;
use warnings;
use FindBin ();
use lib $FindBin::Bin;
use SpecSync::Json qw(decode encode);
use SpecSync::Project qw(own_run store roots);

local $/;
my $call = eval { decode(<STDIN> // '') } or exit 0;
my ($run, $rest) = own_run(ref $call->{tool_input} eq 'HASH' ? $call->{tool_input}{file_path} : undef) or exit 0;
my ($agent) = ($call->{agent_type} // '') =~ /^spec-sync:([\w-]+)\z/;
if (!defined $agent) {
	exit 0 if defined $call->{agent_type} || !defined $call->{cwd};
	my ($data) = $run =~ m{^(.*)/[^/]+/[^/]+\z};
	exit 0 if index("$run/", store($data, (roots($call->{cwd}))[0]) . '/') != 0;
	$agent = 'main';
}
my $fine = $agent ne 'requirements-writer' || $rest =~ m{^intent-\w{8}/[\w-]+\.\w+\z};
print encode({
	hookSpecificOutput => {
		hookEventName => 'PreToolUse',
		permissionDecision => $fine ? 'allow' : 'deny',
		permissionDecisionReason => $fine ? 'Material of spec-sync' : 'Only the folder after "Material:" is yours to read.',
	},
});
