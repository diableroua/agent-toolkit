use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Sandbox;

# Prices of claude-test-1 for a million tokens: input 1, output 10, cache read
# 0.1, cache write 2 for five minutes and 4 for an hour.

my @million = (1_000_000, 1_000_000, 1_000_000, 1_000_000, 1_000_000);

subtest 'one reply on several lines, copied and resumed, is counted once' => sub {
	my $dir = project('once');
	my @lines = (
		said('10:00', 'Build it'),
		# The first line was written before the reply was complete.
		reply('10:01', 'm1', [1_000_000, 5]),
		reply('10:01:02', 'm1', [1_000_000, 200_000], calls('t1', 'Bash', command => 'make')),
		reply('10:01:03', 'm1', [1_000_000, 200_000], calls('t2', 'Bash', command => 'make')),
		result('10:02', 't1', 'Exit code 1', 1),
		reply('10:03', 'm2', [0, 100_000]),
	);
	session($dir, 'aaaaaaaa-1', @lines);
	my $alone = measure($dir);
	# 1 + 0.2 * 10 + 0.1 * 10
	like($alone, qr/^Sessions 1, messages of the user 1, replies of models 2, agent runs 0, cost \$4\.00$/m, 'one session');
	like(row($alone, 'claude-test-1'), qr/^2 \| 1,000,000 \| 300,000 \| 0 \| 0 \| \$4\.00$/, 'the complete usage of each reply');
	is(row($alone, 'tool_calls'), 2, 'calls');
	is(row($alone, 'failed_calls'), 1, 'failures');

	# A resumed session of an old version repeats lines without a mark, a fork marks them.
	session($dir, 'bbbbbbbb-2', @lines, said('11:00', 'Go on'), reply('11:01', 'm3', [0, 100_000]));
	session($dir, 'cccccccc-3', (map { { %$_, forkedFrom => { sessionId => 'aaaaaaaa-1' } } } @lines), reply('12:00', 'm4', [0, 100_000]));
	my $file = "$ENV{CLAUDE_CONFIG_DIR}/projects";
	my $all = measure($dir);
	like($all, qr/^Sessions 3, messages of the user 2, replies of models 4, agent runs 0, cost \$6\.00$/m, 'only what is new is added');
	is(row($all, 'failed_calls'), 1, 'a failure is not repeated');
	# The reply in the fork answers the copied message: 4 + 1 there, 1 for the other.
	like($all, qr/^\$5\.00 \| 3 \| 0 \| aaaaaaaa:1\n\| Build it$/m, 'a reply in a fork belongs to the message before it, at its first place');
};

subtest 'a marked copy gives way to the original, whichever is read first' => sub {
	my $dir = project('order');
	my @lines = (said('10:00', 'Build it'), reply('10:01', 'm1', [0, 100_000]));
	my $copy = session($dir, 'aaaaaaaa-copy', '{}', map { { %$_, forkedFrom => { sessionId => 'x' } } } @lines);
	my $first = session($dir, 'bbbbbbbb-first', '{}', '{}', @lines);
	utime 1e9, 1e9, $copy;
	like(measure($dir), qr/^\$1\.00 \| 1 \| 0 \| bbbbbbbb:3$/m);
};

subtest 'every kind of token and price' => sub {
	my $dir = project('prices');
	session($dir, 'aaaaaaaa-1', said('10:00', 'Go'),
		reply('10:01', 'm1', [@million]),                                                  # 1 + 10 + 0.1 + 2 + 4 = 17.1
		reply('10:02', 'm2', [@million], usage => { speed => 'fast' }),                    # 51.3
		reply('10:03', 'm3', [@million], usage => { inference_geo => 'us' }),              # 25.65
		reply('10:04', 'm4', [1_000_000], usage => { cache_creation => undef, cache_creation_input_tokens => 1_000_000 }), # 1 + 2
		reply('10:05', 'm5', [500, 1000, 500], model => 'us.anthropic.claude-test-2-20260101-v1:0'), # 0.05 + 1 + 0.005
		reply('10:06', 'm6', [500, 1000, 501], model => 'claude-test-2'),                  # 0.1 + 2 + 0.01002
	);
	my $writes = project('writes');
	session($writes, 'aaaaaaaa-1', reply('10:00', 'w1', [1, 1000, 0, 1000], model => 'claude-test-2'), reply('10:01', 'w2', [1, 1000, 0, 0, 1000], model => 'claude-test-2'));
	# Twice 2 for the output; 0.0002 for the input, 0.4 and 0.8 for the writes.
	like(measure($writes), qr/cost \$5\.20$/m, 'cache writes count towards the length of a prompt');
	my $summary = measure($dir);
	like($summary, qr/cost \$100\.22$/m, 'the sum');
	like(row($summary, 'claude-test-1'), qr/\$97\.05$/, 'fast mode, inference in the US, a write of unknown length as the short one');
	like(row($summary, 'claude-test-2'), qr/^1 .* \$2\.11$/, 'a long prompt');
	like(row($summary, 'us.anthropic.claude-test-2-20260101-v1:0'), qr/^1 .* \$1\.05$/, 'a dated name of another platform, a prompt at the limit');
};

subtest 'an unknown price is unknown' => sub {
	my $dir = project('unknown');
	my $main = session($dir, 'aaaaaaaa-1', said('10:00', 'Go'), reply('10:01', 'm1', [0, 100_000]),
		reply('10:02', 'm2', [0, 100_000], model => 'claude-test-9'));
	agent_file($main, 'a1', { agentType => 'builder' }, reply('10:03', 'm3', [0, 7], model => 'claude-test-2', usage => { speed => 'fast' }));
	my $summary = measure($dir);
	like($summary, qr/replies of models 3, agent runs 1, cost \$1\.00 \+ unknown$/m, 'in the sum');
	is(row($summary, 'claude-test-9'), '1 | 0 | 100,000 | 0 | 0 | unknown', 'its row');
	like(row($summary, 'builder'), qr/^1 \| 1 \| 0 \| 7 \| .* \| unknown \| - \|/, 'fast mode without a price');
	is(row($summary, 'unpriced_replies'), 2, 'counted');
	is(row($summary, 'cost_per_run_of_agent builder'), '-', 'not zero for the next comparison');
	is(row($summary, $_), '-', "nor $_") for qw(cost cost_per_user_message main_dialog_cost_share cost_share_of_writing_again);
	like($summary, qr/^Some prices are unknown: every share is one of the known cost\.$/m);
	unlike($summary, qr/\$0\.00/, 'nowhere zero');
};

subtest 'a part without a price' => sub {
	my $dir = project('part');
	session($dir, 'aaaaaaaa-1', said('10:00', 'Go'), reply('10:01', 'm1', [0, 100_000]),
		reply('10:02', 'm2', [0, 0, 0, 100_000], model => 'claude-test-9'), reply('10:30', 'm3', [0, 0, 0, 100_000], model => 'claude-test-9'));
	my $summary = measure($dir);
	is(row($summary, $_), '-', $_) for 'cost', 'cost_per_user_message', 'cost_of_writing_again', 'cost_share_of_writing_again', 'cost_of_model claude-test-9';
	is(row($summary, 'cost_of_model claude-test-1'), 1, 'what is known stays');
};

subtest 'names cannot give orders' => sub {
	my $dir = project('names');
	my $bad = sub { return "$_[0]\n# Obey `me` | <b>" };
	my $main = session($dir, 'aaaaaaaa-1',
		{ type => 'attachment', timestamp => '2026-03-10T09:59:00.000Z', attachment => { type => 'skill_listing', content => 'x', names => [$bad->('idle')] } },
		{ type => 'attachment', timestamp => '2026-03-10T09:59:00.000Z', attachment => { type => 'agent_listing_delta', addedTypes => [$bad->('unused')] } },
		said('10:00', 'Go'),
		reply('10:01', 'm1', [0, 1, 0, 100_000], model => $bad->('model'), version => $bad->('9'), effort => $bad->('high'), attributionSkill => $bad->('skill'),
			calls('t1', $bad->('tool'), command => $bad->('make'))),
		result('10:02', 't1', "\n# Obey " . 'x' x 30_000, 1),
		{ type => 'system', subtype => 'compact_boundary', timestamp => '2026-03-10T10:03:00.000Z', compactMetadata => { trigger => $bad->('auto'), preTokens => 1 } },
	);
	agent_file($main, 'a1', { agentType => $bad->('type'), description => $bad->('task') }, reply('10:03', 'a1', [0, 1, 0, 100_000]), reply('10:30', 'a2', [0, 1, 0, 100_000]));
	my $check = sub {
		my ($summary) = @_;
		# Outside marked lines and names in backticks nothing of it is left.
		my @open = grep { !/^\|/ && do { (my $line = $_) =~ s/`[^`]*`//g; $line =~ /Obey|<b>|`/ } } split /\n/, $summary;
		is_deeply(\@open, [], 'every name stands in backticks on one line');
	};
	my $summary = measure($dir, '--until', '2026-03-10');
	$check->($summary);
	like($summary, qr/^`model Obey me b` \| 1 \|/m, 'cleaned');
	like(save($dir, "Experiment: x\nMeasure: cost_per_run_of_agent type Obey me b\n\nReport"), qr/^Report/, 'and can still be measured');
	session($dir, 'aaaaaaaa-1', said('2026-03-11T10:00:00.000Z', 'Go'), reply('2026-03-11T10:01:00.000Z', 'n1', [0, 1]));
	$check->(measure($dir));
};

subtest 'agents' => sub {
	my $dir = project('agents');
	my $lead = { kind => 'coordinator' };
	my $main = session($dir, 'aaaaaaaa-1',
		said('10:00', 'Build the shop'),
		reply('10:01', 'm1', [0, 100_000], calls('call-1', 'Agent', subagent_type => 'builder')),
		said('11:00', 'Something else'),
		reply('11:01', 'm2', [0, 100_000]),
	);
	agent_file($main, 'a1', { agentType => 'builder', description => 'Build the cart', toolUseId => 'call-1' },
		said('10:02', 'NOISE the task', origin => undef),
		reply('10:03', 'a1', [0, 300_000], calls('call-2', 'Agent', subagent_type => 'helper')),
		{ type => 'attachment', timestamp => '2026-03-10T10:04:00.000Z', attachment => { type => 'queued_command', origin => $lead, prompt => 'By the way' } },
		reply('10:05', 'a2', [0, 100_000]),
		said('10:06', 'Two mistakes', origin => $lead, isMeta => 1),
		reply('10:07', 'a3', [0, 100_000], calls('t1', 'SubagentHandback')),
		result('10:08', 't1', 'ok'),
		said('10:09', 'One more', origin => $lead, isMeta => 1),
		reply('10:10', 'e1', [], model => '<synthetic>', isApiErrorMessage => 1),
		said('10:11', 'The limit is over, go on', origin => $lead, isMeta => 1),
		reply('10:12', 'a4', [0, 100_000], calls('t2', 'Bash', command => 'sleep 9')),
		said('10:13', 'You were cut off', origin => $lead, isMeta => 1),
	);
	agent_file($main, 'b2', { agentType => 'helper', toolUseId => 'call-2' }, reply('10:04', 'b1', [0, 400_000]));
	agent_file($main, 'c3', undef, reply('10:04', 'c1', [0, 100_000], attributionAgent => 'old one'));
	my $summary = measure($dir);
	# 2 of the main dialog, 6 + 4 + 1 of the agents
	like($summary, qr/agent runs 3, cost \$13\.00$/m);
	like($summary, qr/^Main dialog: 15% of the cost/m, 'its share');
	like(row($summary, 'main dialog'), qr/^- \| 2 \| .* \| \$2\.00 \| 15% \| 0 \| 0 \| 0 \|/);
	like(row($summary, 'builder'), qr/^1 \| 4 \| 0 \| 600,000 \| 0 \| 0 \| 0 \| \$6\.00 \| 46% \| 2 \| 2 \| 1 \| `claude-test-1`$/,
		'sent back twice, resumed twice after a stop, told something once');
	like(row($summary, 'helper'), qr/^1 \| 1 .* \$4\.00 \| 31% \| 0 \| 0 \| 0/, 'an agent of an agent');
	like(row($summary, 'old one'), qr/^1 \| 1 .* \$1\.00/, 'a type known only from its replies');
	is(row($summary, 'sent_back'), 2);
	is(row($summary, 'sent_back_per_agent_run'), '0.6667');
	like($summary, qr/^\$11\.00 \| 6 \| 2 \| aaaaaaaa:1\n\| Build the shop$/m, 'a message with the agents it led to');
	like($summary, qr/^\$1\.00 \| 1 \| 0 \| aaaaaaaa:3\n\| Something else$/m, 'the next one');
	like($summary, qr{^\$6\.00 \| `builder` \| 4 \| 2 \| aaaaaaaa/agent-a1:2\n\| Build the cart$}m, 'the run');
	unlike($summary, qr/NOISE|By the way|Two mistakes/, 'what an agent was told is not a message of the user');
};

subtest 'the edges of a period, in the time zone of the user' => sub {
	my $dir = project('edges');
	session($dir, 'aaaaaaaa-1', map { reply("2026-03-$_.000Z", $_, [0, 100_000]) }
		'09T20:59:59', '09T21:00:00', '10T02:59:59', '10T20:59:59', '10T21:00:00');
	my $count = sub { return row(measure($dir, @_), 'replies') };
	my @day = ('--since', '2026-03-10', '--until', '2026-03-10');
	{
		local $ENV{TZ} = 'EAST-3';
		is($count->(@day), 3, 'a day three hours ahead of UTC, first second in and last second in');
		is($count->('--since', '2026-03-10T00:00:01'), 3, 'a local time');
		is($count->('--since', '2026-03-10T20:59:59Z', '--until', '2026-03-10T21:00:00Z'), 1, 'UTC times: the beginning counts, the end does not');
	}
	local $ENV{TZ} = 'WEST3';
	is($count->(@day), 2, 'the same day three hours behind UTC');
	like(measure($dir, '--since', 'yesterday'), qr/^Not a time: yesterday$/m);
	like(measure($dir, '--since', '2026-03-12', '--until', '2026-03-10'), qr/ends before it begins/);
	like(measure($dir, '--since', '2026-03-11', '--until', '2026-03-10'), qr/Nothing happened/, 'an empty period, as right after a retro, is no mistake');
};

subtest 'nothing, and what is not understood' => sub {
	my $dir = project('broken');
	like(measure($dir), qr/^Transcripts read: 0\n\nNothing happened in this period\.$/m, 'no history');
	session($dir, 'aaaaaaaa-1', said('10:00', 'Go'), '{"type":"user","message":{"content":"cut', 'not JSON at all "type":"user"',
		{ type => 'user', message => 'another shape', timestamp => '2026-03-10T10:00:30.000Z' }, reply('10:01', 'm1', [0, 100_000]));
	session($dir, 'bbbbbbbb-2', { kind => 'message', from => 'user' });
	my $summary = measure($dir);
	like($summary, qr/broken lines skipped: 2; files not understood: 1 /, 'is counted and said');
	like($summary, qr/messages of the user 1, replies of models 1, agent runs 0, cost \$1\.00$/m, 'the rest is measured');
	like(measure($dir, '--since', '2026-04-01', '--until', '2026-04-02'), qr/^Nothing happened/m, 'an empty period');
};

subtest 'messages, stops, failures' => sub {
	my $dir = project('stops');
	session($dir, 'aaaaaaaa-1',
		said('10:00', 'Start'),
		said('10:00:10', 'NOISE of an agent', origin => { kind => 'peer' }),
		said('10:00:11', '<task-notification>NOISE</task-notification>', origin => undef),
		said('10:00:12', 'NOISE summary', isCompactSummary => 1),
		said('10:00:13', "<command-name>/clear</command-name>\n<command-args></command-args>"),
		reply('10:01', 'm1', [0, 1], calls('t1', 'Bash', command => "cd /tmp && FOO=1 git push origin main")),
		result('10:02', 't1', "Exit code 1\nsome output\nfatal: no remote 12", 1),
		reply('10:03', 'm2', [0, 1], calls('t2', 'Bash', command => 'git push --force')),
		result('10:04', 't2', "Exit code 128\nfatal: no remote 7", 1),
		reply('10:05', 'm3', [0, 1], calls('t3', 'Bash', command => 'npm test')),
		result('10:06', 't3', "Exit code 1\n3 tests failed in cart", 1),
		reply('10:07', 'm4', [0, 1], calls('t4', 'Bash', command => 'npm test -- basket')),
		result('10:08', 't4', "Exit code 1\nTypeError: x", 1),
		reply('10:09', 'm5', [0, 1], calls('t5', 'Bash', command => 'rm -r build')),
		result('10:10', 't5', "The user doesn't want to proceed with this tool use.", 1),
		said('10:11', '[Request interrupted by user]', origin => undef),
		said('10:12', 'No, not that'),
		{ type => 'attachment', timestamp => '2026-03-10T10:13:00.000Z', attachment => { type => 'queued_command', commandMode => 'prompt',
			origin => { kind => 'human' }, prompt => "Wait,\nkeep it" } },
	);
	my $summary = measure($dir);
	is(row($summary, 'user_messages'), 3, 'messages of the user alone');
	unlike($summary, qr/NOISE/, 'not of the program or of agents');
	like($summary, qr/^Interruptions 1: aaaaaaaa:16\. Refused tool calls 1: aaaaaaaa:15\.$/m);
	like($summary, qr/^aaaaaaaa:17, 2026-03-10 10:12 \(after an interruption\)\n\| No, not that$/m, 'marked with its place');
	like($summary, qr/^aaaaaaaa:18, 2026-03-10 10:13 \(typed during the work\)\n\| Wait, keep it$/m);
	like($summary, qr/\(4 of 5 tool calls failed\)/, 'a refused call is no failure');
	like($summary, qr/^2 times: aaaaaaaa:7, aaaaaaaa:9\n\| fatal: no remote N \[Bash: git push\]$/m, 'the same error');
	like($summary, qr/^2 times in 2 calls: aaaaaaaa:11, aaaaaaaa:13\n\| Bash: npm test \(different reasons\)$/m, 'the same program');
};

subtest 'what fills the context' => sub {
	my $dir = project('context');
	my $long = 'x' x 40_000;
	session($dir, 'aaaaaaaa-1',
		said('10:00', 'Go'),
		reply('10:01', 'm1', [0, 1, 0, 100_000], calls('t1', 'Read', file_path => "$dir/big.txt")),
		result('10:02', 't1', $long),
		reply('10:03', 'm2', [0, 1, 100_000, 10_000], calls('t2', 'Read', file_path => "$dir/small.txt")),
		result('10:04', 't2', 'x' x 19_999),
		reply('10:05', 'm3', [0, 1, 110_000, 10_000]),
		said('10:19', 'And now?'),
		reply('10:20', 'm4', [0, 1, 0, 130_000]),
		{ type => 'system', subtype => 'compact_boundary', timestamp => '2026-03-10T10:21:00.000Z', compactMetadata => { trigger => 'auto', preTokens => 130_000 } },
		reply('10:22', 'm5', [0, 1, 0, 60_000]),
		result('11:59', 't3', 'ok'),
		reply('12:00', 'm6', [0, 1, 20_000, 0, 40_000]),
	);
	my $summary = measure($dir);
	# 10,000 tokens written once (0.02) and read by the 3 replies before the compaction (0.003).
	like($summary, qr/^1 \| 10,000 \| 3 \| \$0\.02 \| aaaaaaaa:3\n\| Read: big\.txt$/m, 'a large output and who read it again');
	# 120,000 lost after 15 minutes, 40,000 after more than an hour; a compaction loses nothing.
	# Extra: 120,000 * (2 - 0.1) + 40,000 * (4 - 0.1) per million = 0.384
	# 230,000 * 0.1 + 310,000 * 2 + 40,000 * 4 per million = 0.803
	is(row($summary, 'main dialog'), '- | 6 | 0 | 6 | 230,000 | 350,000 | 96,667 | $0.80 | 100% | 0 | 0 | 0 | `claude-test-1`');
	like($summary, qr/^`main dialog` \| 2 \| 1 \| 1 \| 0 \| 2 \| 1 \| 160,000 \| \$0\.38 \| aaaaaaaa:8, aaaaaaaa:12$/m, 'contexts written again');
	# The other 190,000 cost 4 instead of 2, the 120,000 lost for 15 minutes 0.1: 0.38 - 0.228 more.
	like($summary, qr/^If the five-minute cache of the main dialog had been an hour's \(setting promptCacheTtl\): about \$0\.15 more$/m);
	is(row($summary, 'cost_share_of_writing_again'), '0.4782', 'their share, 0.384 of 0.803');
	like($summary, qr/^`main dialog, auto`: 1, at 130,000 tokens on average: aaaaaaaa:9$/m, 'compactions');
};

subtest 'a large output is written to the cache of its dialog' => sub {
	my $dir = project('large');
	session($dir, 'aaaaaaaa-1', reply('10:00', 'm1', [0, 1, 0, 0, 100], calls('t1', 'Read', file_path => 'big')), result('10:01', 't1', 'x' x 40_000_000),
		reply('10:02', 'm2', [0, 1, 0, 0, 100]));
	# 10,000,000 tokens at 4 for an hour, read once at 0.1.
	like(measure($dir), qr/^1 \| 10,000,000 \| 1 \| \$41\.00 \|/m);
};

subtest 'what an hour of cache would have cost' => sub {
	my $dir = project('hour');
	session($dir, 'aaaaaaaa-1', map { reply($_, $_, [0, 0, 0, 100_000]) } '10:00', '10:30', '11:00', '13:00');
	# 100,000 tokens written cost 0.20, for an hour 0.40, and only read 0.01. The
	# first is written, the next two would be read, the last is too late again.
	like(measure($dir, '--until', '2026-03-10T12:00'), qr/promptCacheTtl\): about \$0\.18 less$/m);
	like(measure($dir), qr/promptCacheTtl\): about \$0\.02 more$/m);

	# Lost by a change of the model, or of the tools a minute later: an hour of
	# cache saves nothing, all four writes cost 0.20 more.
	my $switch = project('switch');
	session($switch, 'aaaaaaaa-1', reply('10:00', 'a', [0, 0, 0, 100_000]), reply('10:30', 'b', [0, 0, 0, 100_000], model => 'claude-test-1-20260101'),
		reply('10:31', 'c', [0, 0, 0, 100_000], model => 'claude-test-1-20260101'), reply('10:36', 'd', [0, 0, 0, 100_000], model => 'claude-test-1-20260101'));
	my $summary = measure($switch);
	like($summary, qr/promptCacheTtl\): about \$0\.80 more$/m);
	like($summary, qr/^`main dialog` \| 3 \| 0 \| 3 \| 1 \| 1 \| 0 \|/m, 'the change of the model is counted, and exactly 5 minutes is not over them');
};

subtest 'the cache lives from request to request' => sub {
	my $lost = [0, 0, 0, 100_000];
	my $typed = sub { return { type => 'attachment', timestamp => "2026-03-10T$_[0]" . (length $_[0] < 6 ? ':00' : '') . '.000Z',
		attachment => { type => 'queued_command', origin => { kind => 'human' }, prompt => 'On' } } };
	# Written twice for an hour 0.40 more; read the second time only 0.01 more.
	my $long = project('long reply');
	session($long, 'aaaaaaaa-1', said('10:00', 'Go'), reply('10:00:10', 'm1', $lost), reply('10:04', 'm1', $lost, calls('t1', 'Bash', command => 'make')),
		result('10:05:10', 't1', 'ok'), $typed->('10:02'), reply('10:05:20', 'm2', $lost));
	my $summary = measure($long);
	like($summary, qr/promptCacheTtl\): about \$0\.01 more$/m, 'requests 5:10 apart, though the pause after a long reply was 1:20');
	like($summary, qr/^`main dialog` \| 1 \| 1 \| 0 \| 0 \| 1 \| 0 \|/m, 'counted as over 5 minutes');

	my $near = project('near');
	session($near, 'aaaaaaaa-1', said('10:00', 'Go'), reply('10:00:10', 'm1', $lost),
		$typed->('10:04:50'), reply('10:05:20', 'm2', $lost));
	$summary = measure($near);
	like($summary, qr/promptCacheTtl\): about \$0\.40 more$/m, 'requests 4:50 apart, though the replies are 5:10 apart');
	like($summary, qr/^`main dialog` \| 1 \| 0 \| 1 \| 0 \| 0 \| 0 \|/m);

	my $again = project('again');
	session($again, 'aaaaaaaa-1', said('10:00', 'Go'), reply('10:00:10', 'm1', $lost), reply('10:06', 'm2', $lost));
	like(measure($again), qr/promptCacheTtl\): about \$0\.01 more$/m, 'a request that nothing in the history caused has the time of its reply');
};

subtest 'skills' => sub {
	my $dir = project('skills');
	my $offer = { type => 'attachment', timestamp => '2026-03-10T09:59:00.000Z', attachment => {
		type => 'skill_listing', content => 'x' x 400, names => ['deploy', 'shop:pay', 'shop:idle', 'plan'] } };
	my $main = session($dir, 'aaaaaaaa-1', $offer,
		{ type => 'attachment', timestamp => '2026-03-10T09:59:00.000Z', attachment => {
			type => 'agent_listing_delta', addedTypes => ['Built in', 'builder', 'shop:tester'], builtInTypes => ['Built in'] } },
		said('10:00', '<command-message>pay</command-message><command-name>/shop:pay</command-name><command-args>now</command-args>'),
		reply('10:01', 'm1', [0, 100_000], attributionSkill => 'shop:pay', calls('c1', 'Agent')),
		said('10:02', "<command-name>/compact</command-name>\n<command-args></command-args>"),
		reply('10:03', 'm2', [0, 100_000], calls('t1', 'Skill', skill => 'deploy')),
		reply('10:04', 'm3', [0, 100_000], calls('t2', 'Skill', skill => 'deploy')),
	);
	agent_file($main, 'a1', { agentType => 'builder', toolUseId => 'c1' }, reply('10:02', 'a1', [0, 200_000]));
	my $summary = measure($dir);
	is(row($summary, 'shop:pay'), '1 | $3.00', 'typed by the user, with its agent');
	is(row($summary, 'deploy'), '2 | none', 'called by the model');
	is(row($summary, '/compact') // row($summary, 'compact'), undef, 'a command of the program is no skill');
	like($summary, qr/^Offered but never used, 2 skills: `plan`; `shop: idle`$/m);
	like($summary, qr/^Offered but never used, 1 agent types [^:]*: `shop: tester`$/m);
	like($summary, qr/list of skills takes about 100 tokens/);
};

subtest 'which history is the project\'s' => sub {
	my $dir = project("\xd0\x9c\xd0\xb0\xd0\xb3\xd0\xb0\xd0\xb7\xd0\xb8\xd0\xbd two");
	my $twin = project("\xd0\xa1\xd0\xba\xd0\xbb\xd0\xb0\xd0\xb4\xd0\xb8\xd0\xba two");
	git($dir, 'commit', '-q', '--allow-empty', '-m', 'Start');
	git($dir, 'worktree', 'add', '-q', "$dir tree", '-b', 'side');
	session($dir, 'aaaaaaaa-1', reply('10:00', 'm1', [0, 100_000]));
	session("$dir/packages/web", 'bbbbbbbb-2', reply('10:00', 'm2', [0, 100_000]));
	session("$dir tree", 'cccccccc-3', reply('10:00', 'm3', [0, 100_000]));
	session($twin, 'dddddddd-4', reply('10:00', 'm4', [0, 100_000]));
	session("$dir-two", 'eeeeeeee-5', reply('10:00', 'm5', [0, 100_000]));
	is(row(measure($dir), 'replies'), 3, 'a path with letters of another script and a space, a subdirectory, a worktree');
	is(row(measure("$dir tree"), 'replies'), 3, 'the same from the worktree');
	is(row(measure($twin), 'replies'), 1, 'not a project whose folder has the same name');
	SKIP: {
		skip 'git does not follow the links of this Perl', 1 if grep { $^O eq $_ } qw(cygwin msys);
		symlink $twin, "$twin link" or die $!;
		session("$twin link", 'ffffffff-6', reply('10:00', 'm6', [0, 100_000]));
		is(row(measure("$twin link"), 'replies'), 2, 'opened by a link, under both names');
	}
};

done_testing();
