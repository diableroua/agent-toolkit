use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use JSON::PP ();
use Test::More;
use Sandbox;

# What the texts of the agents must hold, because others rely on it.

my $plugin = "$SCRIPTS/..";
my ($skill, $code, $task) = map { read_file("$plugin/$_") // '' } 'skills/findings/SKILL.md', 'agents/code-reviewer.md', 'agents/task-reviewer.md';
sub head { return $_[0] =~ /\A---\n(.*?)^---\n/ms ? $1 : '' }

# As they stood in the code reviewer before they moved. One text for both
# reviewers, so that a severity means the same after a task and before a merge.
my $COMMON = <<'END';
One entry per defect, the worst first:

`severity | file:line | what breaks | when: the input or steps, and the wrong result | fix in one line | ran or read`

`ran` means that you executed the failure in this review and saw the wrong result.

- **blocker**: wrong results, lost data, a security hole or a crash in ordinary use.
- **major**: the same in a less usual case, a broken contract or project rule, a false statement that someone will act on, important behaviour without a test.
- **minor**: worth fixing, does little harm today.
- **question**: you could not show the failure; say what would settle it.
END

subtest 'the common form of a finding' => sub {
	like(head($skill), qr/^user-invocable: false$/m, 'only agents load it');
	ok(index($skill, $COMMON) >= 0, 'the entry line and the severities, word for word');
	for (['code-reviewer', $code], ['task-reviewer', $task]) {
		my ($name, $text) = @$_;
		like(head($text), qr/^skills:\n(?:  - .*\n)*  - change-review:findings$/m, "$name loads it");
		unlike($text, qr/^- \*\*blocker\*\*/m, "$name has no severities of its own");
	}
};

subtest 'the reviewer of a task' => sub {
	like(head($task), qr/^name: task-reviewer$/m, 'its name');
	like(head($task), qr/^tools: Read, Grep, Glob, Bash$/m, 'its tools');
	unlike(head($task), qr/^(?:model|effort|omitClaudeMd):/m, 'names no model and no effort, and gets the rules of the project');
	ok(index($task, $_) >= 0, "holds: $_") for 'Folder:', 'Task:', 'Report:', 'Diff:', 'Commits: BASE..HEAD', 'Constraints:', 'Findings:',
		'Spec compliance:', 'Cannot verify from the diff:', 'Task quality: Approved | Needs fixes', '`ADDRESSED`', '`NOT ADDRESSED`', '`ordered by the task`', 'Checks: at most twelve lines', '--recover --stop', 'git status --porcelain';
	# In the first real runs the bare name of a test cost a call: mutate.pl refuses it.
	like($task, qr/the green run prints too, such as the bare name of a test, are refused/, 'says that the name of a test alone is no proof');
	unlike($task, qr/--stop all/, 'leaves the runs of others alone');
	cmp_ok(scalar(split /\n/, $task), '<=', 100, 'is short');
};

# A refused command in the text would cost every review a detour.
subtest 'the hook lets its commands run' => sub {
	my $dir = repo('my shop');
	commit_file($dir, 'src/limit.py', "if count > limit:\n");
	my @commands = $task =~ /^```bash\n(.*?)^```$/msg;
	ok(@commands >= 2, 'there are commands');
	for my $command (@commands) {
		$command =~ s/\$\{CLAUDE_PLUGIN_ROOT\}/$plugin/g;
		$command =~ s/\$\{CLAUDE_PLUGIN_DATA\}/$ENV{CLAUDE_CONFIG_DIR}\/plugins\/data\/change-review/g;
		$command =~ s/FOLDER/$dir/g;
		my ($out) = run_script($dir, 'guard-merge.pl', JSON::PP->new->utf8->encode({
			tool_name => 'Bash', tool_input => { command => $command }, cwd => $dir, agent_type => 'change-review:task-reviewer',
		}));
		is($out, '', (split /\n/, $command)[0]);
	}
};

is(JSON::PP->new->decode(read_file("$plugin/.claude-plugin/plugin.json"))->{version}, '0.2.0', 'the version');

done_testing();
