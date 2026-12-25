use strict;
use warnings;
use utf8;
use FindBin ();
use lib "$FindBin::Bin/lib";
use File::Temp ();
use JSON::PP ();
use Test::More;
use Sandbox;

my $out = File::Temp->newdir;
binmode $_, ':utf8' for Test::More->builder->output, Test::More->builder->failure_output;

sub request {
	my ($dir, @args) = @_;
	my ($text) = run_script($dir, 'collect.pl', '', '--out', "$out", @args, 'uncommitted');
	my ($folder) = $text =~ /request-checker, exactly:\nMaterial: (.*)/ or die $text;
	my $request = read_file("$folder/request.md");
	utf8::decode($request);
	return ($request, $text);
}

sub changed_repo {
	my $dir = repo();
	write_file("$dir/price.js", "export const price = 2;\n");
	return $dir;
}

my $true = JSON::PP::true;

subtest 'only what the user wrote' => sub {
	my $dir = changed_repo();
	my $peer = { kind => 'peer', from => 'a1' };
	transcript($dir, 'one',
		{ type => 'mode', mode => 'default' },
		user_says("Double the price.\nКириллица и \"кавычки\" остаются"),
		user_says('Typed in another program', origin => undef, promptSource => 'sdk'),
		user_says([{ type => 'text', text => 'See the picture' }, { type => 'image', source => {} }]),
		user_says('Written by an old version', origin => undef, promptSource => undef),
		user_says('Yes, do that', promptSource => 'suggestion_accepted'),
		user_says("<command-message>deploy</command-message>\n<command-name>/deploy</command-name>\n<command-args>to staging only</command-args>"),
		user_says('Keep this.<system-reminder>NOISE reminder</system-reminder>'),
		{ type => 'attachment', timestamp => stamp_of(time + 6), attachment => {
			type => 'queued_command', commandMode => 'prompt', origin => { kind => 'human' }, prompt => 'Typed while Claude worked' } },
		{ type => 'user', timestamp => stamp_of(time + 7), toolUseResult => { answers => { 'Which currency?' => 'Euro' } },
			message => { role => 'user', content => [{ type => 'tool_result', content => 'NOISE result' }] } },

		user_says('NOISE agent', origin => $peer, promptSource => 'system', isMeta => $true),
		user_says('NOISE agent without the other marks', origin => $peer, promptSource => undef),
		user_says('NOISE summary', origin => undef, isCompactSummary => $true),
		user_says('This session is being continued from a previous conversation. NOISE', origin => undef, promptSource => undef),
		user_says('NOISE side', isSidechain => $true),
		user_says('<task-notification>NOISE</task-notification>', origin => undef, promptSource => undef),
		user_says('<local-command-stdout>NOISE</local-command-stdout>', origin => undef, promptSource => undef),
		user_says('<bash-stdout>NOISE</bash-stdout>', origin => undef, promptSource => undef),
		user_says('[Request interrupted by user]', origin => undef, promptSource => undef),
		user_says("<command-name>/clear</command-name>\n<command-args></command-args>"),
		user_says([{ type => 'tool_result', content => 'NOISE tool' }], origin => undef, promptSource => undef),
		{ type => 'attachment', timestamp => stamp_of(time + 6), attachment => {
			type => 'queued_command', commandMode => 'task-notification', origin => { kind => 'task-notification' }, prompt => 'NOISE done' } },
		{ type => 'assistant', timestamp => stamp_of(time + 5), message => { role => 'assistant', content => [{ type => 'text', text => 'NOISE "type":"user"' }] } },
		'{"type":"user","broken',
		{ type => 'user', message => 'NOISE of another shape', timestamp => stamp_of(time) },
	);
	my ($request, $said) = request($dir);
	like($request, qr/\Q$_\E/, $_) for (
		"Double the price.\nКириллица и \"кавычки\" остаются", 'Typed in another program', 'See the picture',
		'[image, not shown here]', 'Written by an old version', '/deploy to staging only', 'Keep this.',
		'Typed while Claude worked', "Question from Claude: Which currency?\nAnswer: Euro",
		"suggested by Claude, sent by the user\n\nYes, do that",
	);
	unlike($request, qr/NOISE|interrupted|\/clear|NO REQUEST/, 'nothing else');
	like($said, qr/Request: 9 message/, 'counted');
};

subtest 'when and where' => sub {
	my $dir = changed_repo();
	my $elsewhere = "$dir-two";
	my $old = user_says('Asked long before', timestamp => stamp_of(time - 9000));
	my $fork = user_says('Asked now');
	transcript($dir, 'one', $old, $fork);
	transcript($dir, 'forked', $fork);
	transcript("$dir/packages/web", 'sub', user_says('Asked in a subdirectory'));
	transcript($elsewhere, 'other', user_says('NOISE of a project with a similar name'));
	transcript('/somewhere/else', 'current', user_says('Asked in this session, started elsewhere'));
	my ($request) = request($dir);
	like($request, qr/since the change began.*Asked now.*for context.*Asked long before/s, 'older messages are kept apart');
	is(scalar(() = $request =~ /Asked now/g), 1, 'a forked session does not repeat messages');
	like($request, qr/Asked in a subdirectory/, 'a session of a subdirectory');
	unlike($request, qr/NOISE|started elsewhere/, 'not of other projects');
	($request) = request($dir, '--session', 'current');
	like($request, qr/started elsewhere/, 'the current session counts wherever it began');
};

subtest 'no request is said, not invented' => sub {
	my $dir = changed_repo();
	my ($request, $said) = request($dir);
	like($request, qr/NO REQUEST FOUND/, 'no transcripts at all');
	like($said, qr/Request: NONE FOUND in 0 transcript/, 'the main session hears it');
	transcript($dir, 'one', { kind => 'message', from => 'user', words => 'A format of the future' });
	($request, $said) = request($dir);
	like($request, qr/NO REQUEST FOUND/, 'an unknown format');
	like($said, qr/1 transcript\(s\) hold no record of a known kind/, 'is reported');
	local $ENV{CLAUDE_CONFIG_DIR} = "$out/nowhere";
	like((request($dir))[0], qr/NO REQUEST FOUND/, 'no Claude folder');
};

done_testing();
