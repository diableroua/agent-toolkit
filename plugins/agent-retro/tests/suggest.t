use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Sandbox;
use AgentRetro::Json qw(encode decode);

$ENV{CLAUDE_PLUGIN_DATA} = data();

# What Claude is told by the hook, '' when it is silent.
sub hook {
	my ($dir, %more) = @_;
	my ($out, $code) = run_script('suggest.pl', encode({ hook_event_name => 'SessionStart', cwd => $dir, %more }));
	return "EXIT $code" if $code;
	return '' if $out eq '';
	my $answer = eval { decode($out)->{hookSpecificOutput} } or return "BROKEN $out";
	is($answer->{hookEventName}, $more{hook_event_name} // 'SessionStart', 'names its event');
	return $answer->{additionalContext};
}

sub merges {
	my ($dir, $count, $name) = @_;
	for (1 .. $count) {
		git($dir, 'checkout', '-q', '-b', 'work');
		git($dir, 'commit', '-q', '--allow-empty', '-m', 'Work');
		git($dir, 'commit', '-q', '--allow-empty', '-m', 'More work');
		git($dir, 'checkout', '-q', 'main');
		git($dir, 'merge', '-q', '--no-ff', '-m', $name // 'Merge work', 'work');
		git($dir, 'branch', '-q', '-D', 'work');
	}
}

# As if the plugin had come to the project a day ago.
sub yesterday {
	my ($name, %more) = @_;
	my ($file) = grep { m{/\Q$name\E-\w+/state\.json\z} } files_in(data());
	write_file($file, encode({ %{ state($name) }, first_seen => time - 86400, %more }));
}

my $dir = project('shop');
git($dir, 'commit', '-q', '--allow-empty', '-m', 'Start');
$ENV{CLAUDE_PLUGIN_OPTION_MERGES} = 3;

subtest 'silent until there are enough merges' => sub {
	merges($dir, 3);
	is(hook($dir), '', 'the first time it only notes the day');
	yesterday('shop', first_seen => time + 5);
	is(hook($dir), '', 'merges from before do not count');
	yesterday('shop');
	$ENV{CLAUDE_PLUGIN_OPTION_MERGES} = 4;
	is(hook($dir), '', 'one too few');
	git($dir, 'commit', '-q', '--allow-empty', '-m', 'A commit is no merge');
	is(hook($dir), '', 'nor are commits');
	git($dir, 'commit', '-q', '--allow-empty', '-m', 'A squashed pull request (#12)');
};

subtest 'silent when it should not speak' => sub {
	is(hook($dir, agent_id => 'a1'), '', 'to an agent');
	{
		local $ENV{CLAUDE_PLUGIN_OPTION_MERGES} = 0;
		is(hook($dir), '', 'switched off');
	}
	is((run_script('suggest.pl', 'not JSON'))[1], 0, 'a strange input stops nothing');
	is(scalar run_script('suggest.pl', 'not JSON'), '', 'and says nothing');
	my $plain = data() . '/../no repository';
	write_file("$plain/a.txt", '');
	is(hook($plain), '', 'outside git');
	is(state('no-repository'), undef, 'and nothing is kept');
};

subtest 'speaks once' => sub {
	my $said = hook($dir, hook_event_name => 'PostToolUse', tool_name => 'Bash');
	like($said, qr{^4 merges since agent-retro was installed\. .*/agent-retro:retro.* Do not start it unasked}, 'three merges and a squashed request');
	merges($dir, 1);
	is(hook($dir), '', 'not a second time');
};

subtest 'and again after a retro' => sub {
	session($dir, 'aaaaaaaa-1', said('10:00', 'Go'));
	measure($dir);
	run_script('save.pl', 'Report', '--data', data(), '--project', $dir);
	is(state('shop')->{suggested}, undef, 'the retro resets it');
	is(hook($dir), '', 'nothing new was merged');
	my $state = state('shop');
	$state->{retros}[0]{until} = time - 86400;
	yesterday('shop', retros => $state->{retros});
	like(hook($dir), qr/^5 merges since the last retro/, 'counted from the last retro');
};

subtest 'ten without a setting' => sub {
	delete $ENV{CLAUDE_PLUGIN_OPTION_MERGES};
	my $other = project('other');
	git($other, 'commit', '-q', '--allow-empty', '-m', 'Start');
	hook($other);
	yesterday('other');
	git($other, 'commit', '-q', '--allow-empty', '-m', "Request (#$_)") for 1 .. 9;
	is(hook($other), '', 'nine are not enough');
	git($other, 'commit', '-q', '--allow-empty', '-m', 'Request (#10)');
	like(hook($other), qr/^10 merges/);
};

subtest 'light' => sub {
	unlike(read_file("$PLUGIN/scripts/suggest.pl"), qr{History|session_files|projects}, 'it has no way to the history');
	my $start = time;
	hook($dir) for 1 .. 5;
	cmp_ok(time - $start, '<=', 10, 'five runs, with a wide margin for a slow computer');
};

done_testing();
