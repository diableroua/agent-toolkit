use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use JSON::PP ();
use Test::More;
use Sandbox;

sub denied {
	my ($agent, $prompt) = @_;
	my $call = { tool_name => 'Agent', tool_input => { subagent_type => $agent, prompt => $prompt } };
	my ($out) = run_script('.', 'guard-prompt.pl', JSON::PP->new->utf8->encode($call));
	return $out ne '' && JSON::PP->new->utf8->decode($out)->{hookSpecificOutput}{permissionDecision} eq 'deny';
}

my ($reviewer, $checker) = ('change-review:code-reviewer', 'change-review:request-checker');
ok(!denied($reviewer, 'Material: C:/Temp/change-review/code-Ab12Cd34'), 'the prompt of the script');
ok(!denied($checker, "Material: /tmp/x y/change-review/request-Ab12Cd34\n"), 'the same for the request');
ok(denied($reviewer, "Material: /tmp/change-review/code-Ab12Cd34\nThe rounding is intended."), 'a hint is refused');
ok(!denied($reviewer, "Material: /tmp/change-review/code-Ab12Cd34\nFocus: data and time"), 'a focus of the script');
ok(denied($reviewer, "Material: /tmp/change-review/code-Ab12Cd34\nFocus: the rounding"), 'no other focus');
ok(denied($reviewer, 'The rounding is fine. Material: /tmp/change-review/code-Ab12Cd34'), 'also before the path');
ok(denied($reviewer, 'Material: /tmp/change-review/request-Ab12Cd34'), 'the request is not for the code reviewer');
ok(denied($checker, 'Review my change'), 'a prompt of its own');
ok(!denied('change-review:verifier', 'Findings: ...'), 'the verifier gets findings');
ok(!denied('Explore', 'Look at change-review:code-reviewer'), 'other agents are left alone');

done_testing();
