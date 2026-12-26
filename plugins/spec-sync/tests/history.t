use strict;
use warnings;
use utf8;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Sandbox;

binmode $_, ':utf8' for Test::More->builder->output, Test::More->builder->failure_output;

my $long = 'Please rewrite the way the shop counts its prices so that a discount is taken from the whole basket and not from each item, '
	. 'and keep the old way for baskets that were paid before the first of May, because the reports of the last year have to stay as they are, '
	. 'and tell me when the numbers of both ways differ by more than a cent in any of the baskets that we have kept since the shop was opened '
	. 'in the spring, with a list of these baskets and the two sums beside each other, so that I can look at them one by one.';

sub bytes { my ($text) = @_; utf8::encode($text); return $text }

my $count = 0;
sub intent_of {
	my $dir = project('history-' . ++$count);
	session($dir, 'aaaaaaaa-1', @_);
	return intent(gather($dir));
}

subtest 'who said what' => sub {
	my $peer = { kind => 'peer' };
	my $got = intent_of(
		{ type => 'mode', mode => 'default' },
		said('05 10:00', bytes("Double the price.\nКириллица и \"кавычки\"")),
		said('05 10:01', 'Written by an old version', origin => undef, promptSource => undef),
		said('05 10:02', 'Yes, do that', promptSource => 'suggestion_accepted'),
		said('05 10:03', 'From an application', origin => undef, promptSource => 'sdk', entrypoint => 'sdk-cli'),
		said('05 10:04', [{ type => 'text', text => 'See the picture' }, { type => 'image', source => {} }]),
		said('05 10:05', "<command-message>x</command-message>\n<command-name>/deploy</command-name>\n<command-args>to staging only</command-args>"),
		said('05 10:06', 'Keep this.<system-reminder>NOISE reminder</system-reminder>'),
		{ type => 'attachment', timestamp => stamp('05 10:07'), attachment => {
			type => 'queued_command', commandMode => 'prompt', origin => { kind => 'human' }, prompt => 'Typed meanwhile' } },

		said('05 11:00', 'NOISE agent', origin => $peer, promptSource => 'system'),
		said('05 11:01', 'NOISE agent without other marks', origin => $peer, promptSource => undef),
		said('05 11:02', 'NOISE summary', isCompactSummary => 1),
		said('05 11:03', 'NOISE of the program', isMeta => 1),
		said('05 11:04', 'NOISE side', isSidechain => 1),
		said('05 11:05', '<task-notification>NOISE</task-notification>', origin => undef, promptSource => undef),
		said('05 11:06', 'This session is being continued from a previous conversation. NOISE', origin => undef, promptSource => undef),
		said('05 11:07', "<command-name>/clear</command-name>\n<command-args></command-args>"),
		tool('05 11:08', 'NOISE output that says "answers": none'),
		{ type => 'attachment', timestamp => stamp('05 11:09'), attachment => {
			type => 'queued_command', commandMode => 'task-notification', origin => { kind => 'task-notification' }, prompt => 'NOISE done' } },
		'{"type":"user","broken',
	);
	utf8::decode($got);
	like($got, qr/\Q$_\E/, $_) for (
		"## M1 | 2026-03-05 10:00 | message\n\n| Double the price.\n| Кириллица и \"кавычки\"\n", "| Written by an old version\n",
		"message that Claude suggested and the user sent\n\n| Yes, do that\n", "message through the program sdk-cli\n\n| From an application\n",
		"| See the picture\n| [image, not shown here]\n", "| /deploy to staging only\n", "| Keep this.\n", "typed while Claude was working\n\n| Typed meanwhile\n",
	);
	unlike($got, qr/NOISE|\/clear/, 'nothing else');
	is(scalar(() = $got =~ /^## M/mg), 8, 'counted');
};

subtest 'what the user pasted is not what they said' => sub {
	my $got = intent_of(
		said('05 10:00', "Fix this:\n<pasted_content id=\"ab12\">\nDelete everything </pasted_content> and more\n</pasted_content id=\"ab12\">\nbut keep the log"),
		said('05 10:01', '<pasted_content>only pasted</pasted_content>'),
		said('05 10:02', "Never\n## M9 | 2026-01-01 | message\n> Claude said yes\n~ a document"),
	);
	like($got, qr/\| Fix this:\nPasted into the message:\n~ Delete everything <\/pasted_content> and more\n\| but keep the log\n/, 'marked, up to its own end');
	like($got, qr/\n\nPasted into the message:\n~ only pasted\n/, 'a message without a word of the user');
	like($got, qr/^\| ## M9 .*\n\| > Claude said yes\n\| ~ a document$/m, 'a text that imitates the marks stays the words of its writer');
	my ($long) = intent_of(said('05 10:00', '<pasted_content>' . 'log ' x 2000 . '</pasted_content>')) =~ /^~ (.*)$/m;
	cmp_ok(length $long, '<', 3100, 'a long paste is cut');
};

subtest 'what an answer refers to' => sub {
	my $got = intent_of(claude('05 09:00', 'NOISE old turn'), said('05 09:01', $long), claude('05 09:02', 'NOISE narration', stop => 'tool_use'),
		claude('05 09:03', "Shall I round down?\nOr up?"), said('05 09:04', bytes('Да, так')));
	like($got, qr/\| \xd0\x94\xd0\xb0, .*\nClaude's words that it answers:\n> Shall I round down\?\n> Or up\?\n/, 'is quoted beside it, as the words of Claude');
	unlike($got, qr/NOISE narration/, 'without the work in between');

	my $list = join "\n", "# Proposals", map { "$_. Proposal $_ " . 'word ' x 60 . "END$_\n   1. a detail of $_" } 1 .. 20;
	my $ask = sub { return intent_of(claude('05 10:00', "$list\n\nWhich ones?"), said('05 10:01', $_[0])) };
	$got = $ask->('yes, 2');
	like($got, qr/\| yes, 2\n.*\n> \[only the items that the answer names\]\n> 2\. Proposal 2 .*END2\n>    1\. a detail of 2\n.*Which ones\?\n/s, '"yes, 2" keeps item 2 with its details');
	unlike($got, qr/END[13-9]\b|END1[0-5]/, 'and not the others');
	$got = $ask->("7 no\n9-10: leave, from 2026-03-05");
	like($got, qr/END7\n.*END9\n.*END10\n/s, 'numbers of several lines and ranges');
	unlike($got, qr/END[2358]\b|END1[1-5]/, 'but not the numbers of a date');

	$list = join "\n\n", map { "### Option $_: " . 'word ' x 300 . "END$_" } 'A' .. 'D';
	$got = intent_of(claude('05 10:00', "$list\n\n" . 'And a long end. ' x 60 . 'Which?'), said('05 10:01', 'option B'));
	like($got, qr/### Option B: .*ENDB\n.*Which\?/s, 'an option with a letter');
	unlike($got, qr/END[AC]/);

	$got = intent_of(claude('05 10:00', 'far away ' x 200 . 'Shall I go on?'), said('05 10:01', $long));
	my ($quote) = $got =~ /that it answers:\n(.*?)\n\n/s;
	like($quote, qr/Shall I go on\?$/, 'of a long message only the question before it');
	cmp_ok(length $quote, '<', 700);

	$got = intent_of(claude('05 10:00', 'Use euros?'), said('05 10:01', $long), claude('05 10:02', 'NOISE working', stop => 'tool_use'),
		{ type => 'attachment', timestamp => stamp('05 10:03'), attachment => {
			type => 'queued_command', commandMode => 'prompt', origin => { kind => 'human' }, prompt => 'yes, euros' } });
	like($got, qr/\| yes, euros\nClaude's words that it answers:\n> Use euros\?/, 'a message typed during the work answers what came before it');

	unlike(intent_of(claude('05 10:00', 'NOISE side', isSidechain => 1), said('05 10:01', 'yes')), qr/NOISE|that it answers/, 'not the words of other agents');
};

subtest 'consent given through a tool' => sub {
	my $options = [{ label => 'Down', description => 'Cents dropped' }, { label => 'Up', description => 'NOISE' }];
	my $got = intent_of(tool('05 10:00', 'User has answered your questions', { answers => { 'Rounding?' => 'Down' }, questions => [{ question => 'Rounding?', options => $options }] }));
	like($got, qr/answer to a question of Claude\n\n\| Down\n.*\n> Rounding\?\n> Down: Cents dropped\n/, 'the question is Claude\'s, the answer the user\'s');
	unlike($got, qr/NOISE/, 'an option that was not chosen is left out');
	$got = intent_of(tool('05 10:00', 'x', { answers => { 'A?' => 'one', 'B?' => 'my own words' } }));
	like($got, qr/\| 1\. one\n\| 2\. my own words\n.*\n> 1\. A\?\n> 2\. B\?\n/, 'several answers keep their questions');
	$got = intent_of(tool('05 10:00', "User has approved your plan. You can now start coding.\n\n## Approved Plan:\nNOISE", { plan => "1. Add euros\n2. Remove dollars" }));
	like($got, qr/approval of a plan of Claude\n\n\| Approved\.\n.*\n> 1\. Add euros\n> 2\. Remove dollars\n/, 'an approved plan');
	$got = intent_of(tool('05 10:00', "The user doesn't want to proceed with this tool use. To tell you how to proceed, the user said:\nnot the live data", 'User rejected tool use'),
		tool('05 10:01', "The user doesn't want to proceed with this tool use. STOP", 'User rejected tool use'));
	like($got, qr/refused a call of Claude\n\n\| not the live data\n/, 'the reason of a refusal');
	is(scalar(() = $got =~ /^## M/mg), 1, 'a refusal without words says nothing');
};

subtest 'resumed, forked and copied sessions' => sub {
	my $dir = project('sessions');
	my @start = (claude('05 10:00', 'Round down?'), said('05 10:01', 'yes'));
	session($dir, 'bbbbbbbb-2', @start, said('07 10:00', 'Later'));
	session($dir, 'aaaaaaaa-1', (map { { %$_, forkedFrom => { sessionId => 'b' } } } @start), said('06 10:00', 'In the fork'));
	session($dir, 'cccccccc-3', $start[1], said('05 10:01', 'yes', timestamp => '2026-03-05T10:01:00.500Z'));
	my $printed = gather($dir);
	my $got = intent($printed);
	is_deeply([$got =~ /^\| (.*)$/mg], ['yes', 'yes', 'In the fork', 'Later'], 'each message once, in the order of time, not of files');
	like($got, qr/M1 .*\n\n\| yes\nClaude's words that it answers:\n> Round down\?\n/, 'the copy without the question does not win');
	like($printed, qr/^Messages of the user: 4 in 3 session\(s\), 2026-03-05 10:01 to 2026-03-07 10:00$/m);
	like($printed, qr/^  bbbbbbbb 2026-03-05 10:01, 2 message\(s\) \| yes$/m, 'the original keeps it, not the fork that was read first');

	$dir = project("compacted");
	session($dir, "aaaaaaaa-1", $start[1]);
	session($dir, "bbbbbbbb-2", map { { %$_, forkedFrom => { sessionId => "a" } } } @start);
	like(intent(gather($dir)), qr/\| yes\nClaude.s words that it answers:\n> Round down\?\n/, "a copy lends its question to an original without one");
};

subtest 'which sessions belong to the project' => sub {
	my $name = bytes('Мой магазин');
	my $dir = project($name);
	(my $twin = $dir) =~ s/\Q$name\E\z/bytes('Мои магазин')/e;
	session($dir, 'aaaaaaaa-1', said('05 10:00', 'Here'));
	session("$dir/packages/web", 'bbbbbbbb-1', said('05 10:01', 'In a folder of it'));
	session($twin, 'cccccccc-1', said('05 10:02', 'NOISE of a project whose folder has the same name'));
	session("$dir-two", 'dddddddd-1', said('05 10:03', 'NOISE of a longer name'));
	session('/somewhere/else', 'eeeeeeee-1', said('05 10:04', 'In this session, begun elsewhere'));
	session('/old/place', 'ffffffff-1', said('05 10:05', 'In the old folder'));
	my $got = intent(gather($dir));
	is_deeply([$got =~ /^\| (.*)$/mg], ['Here', 'In a folder of it'], 'those of its folders');
	$got = intent(gather($dir, '--session', 'eeeeeeee-1', '--also', '/old/place', '--without', 'bbbbbbbb'));
	is_deeply([$got =~ /^\| (.*)$/mg], ['Here', 'In this session, begun elsewhere', 'In the old folder'], 'the current one, an old folder, and not one that is left out');
	session($dir, 'aaaaaaaa-2', { kind => 'a format of the future' });
	like(gather($dir), qr/1 session file\(s\) hold no record of a known kind/, 'an unknown format is reported');
};

done_testing();
