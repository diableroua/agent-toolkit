use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Sandbox;

subtest 'each stage names the next one' => sub {
	my $dir = repo();
	git($dir, 'checkout', '-q', '-b', 'cart');
	my %next = (
		'superpowers:brainstorming' => 'superpowers:writing-plans', 'superpowers:writing-plans' => 'the build begins',
		'superpowers:executing-plans' => 'change-review:review', 'superpowers:subagent-driven-development' => 'change-review:review',
		'evidence-tests:prove' => 'change-review:review', 'change-review:review' => 'superpowers:finishing-a-development-branch',
	);
	like(told($dir, $_), qr/^stage-link, the process of this project: .*\Q$next{$_}\E/s, $_) for sort keys %next;
	like(told($dir, 'brainstorming'), qr/main gets no commit without/, 'the name of the plugin may be missing, and the default branch is named');
	like(told($dir, 'superpowers:brainstorming'), qr/DESIGN > plan > build > proof \(tasks marked in the plan\) > review > merge\./, 'the order comes from the list');
	like(told($dir, 'superpowers:brainstorming'), qr/small change \(up to 60 changed lines in up to 3 files\).*needs neither plan nor proof/, 'what a small change does not need');
	unlike(told($dir, $_), qr/\{\w+\}/, "nothing is left unfilled: $_") for sort keys %next;
	like(note($dir), qr/^\d+\ts1\tcart\t\w{40}\tdesign\tbegun\t$/m, 'and it is noted');
	is(git($dir, 'status', '--porcelain'), '', 'outside the files of the project');
	my $typed = hook('begin', $dir, hook_event_name => 'UserPromptExpansion', command_name => 'superpowers:writing-plans');
	like($typed->{additionalContext}, qr/PLAN/, 'also when the user types it');
};

subtest 'the review of each task' => sub {
	my $dir = repo();
	git($dir, 'checkout', '-q', '-b', 'cart');
	my $text = told($dir, 'superpowers:subagent-driven-development');
	like($text, qr/the agent change-review:task-reviewer does it/, 'the build names the reviewer');
	unlike($text, qr/\{\w+\}/, 'nothing is left unfilled');
	unlike(told($dir, 'superpowers:subagent-driven-development', agent_id => 'a1'), qr/task-reviewer/, 'not to an agent that builds a part');
	unlike(told(repo('change-review' => 0), 'superpowers:subagent-driven-development'), qr/task-reviewer/, 'not without change-review');
};

subtest 'silent' => sub {
	my $dir = repo();
	is(told($dir, $_), '', "for $_") for qw(superpowers:test-driven-development review:review-pr tdd:brainstorming simplify);
	is(told(repo(superpowers => 0), 'change-review:review'), '', 'in a project without the process');
	is(told(repo(superpowers => undef), 'change-review:review'), '', 'in a project that has not decided');
	{ local $ENV{STAGE_LINK} = 'off'; is(told($dir, 'superpowers:brainstorming'), '', 'switched off') }
	ok(!-e "$dir/.git/stage-link", 'and nothing is noted');
	is_deeply([(hook('begin', $dir, hook_event_name => 'PostToolUse', tool_name => 'Skill', tool_input => 'strange'))], [{}], 'a strange call stops nothing');
	(my $plain = $dir) =~ s/[^\/]+\z/no repository/;
	mkdir $plain;
	is(told($plain, 'superpowers:brainstorming'), '', 'outside git');
};

subtest 'only what is there' => sub {
	my $dir = repo('change-review' => 0, 'evidence-tests' => undef, 'spec-sync' => 0);
	unlike(told($dir, 'superpowers:executing-plans'), qr/change-review|evidence-tests/, 'the build names no plugin that is off or missing');
	unlike(told($dir, 'superpowers:writing-plans'), qr/\*\*Proof/, 'and the plan has no marks for it');
};

subtest 'an agent that builds a part' => sub {
	my $dir = repo();
	git($dir, 'checkout', '-q', '-b', 'part');
	my $text = told($dir, 'superpowers:executing-plans', agent_id => 'a1');
	like($text, qr/ends with the last task/, 'stops before review and merge');
	unlike($text, qr/change-review:review/, 'and is not sent there');
	like(note($dir), qr/\tpart\t\w+\tbuild\tbegun/, 'its stage is noted');
	is(told($dir, 'superpowers:brainstorming', agent_id => 'a1'), '', 'no other stage is for an agent');
};

subtest 'before the menu' => sub {
	my $dir = repo();
	git($dir, 'checkout', '-q', '-b', 'cart');
	commit_file($dir, 'cart.js', "1\n" x 100);
	like(told($dir, 'superpowers:finishing-a-development-branch'), qr/Before the menu come the open stages \(superpowers:brainstorming, superpowers:writing-plans, change-review:review\)/, 'open stages');
	reviewed($dir, 'passed', 'main', 'cart');
	commit_file($dir, 'docs/plans/cart.md', plan_text());
	reviewed($dir, 'passed', 'main', 'cart');
	my $text = told($dir, 'superpowers:finishing-a-development-branch');
	unlike($text, qr/Before the menu/, 'nothing is open');
	like($text, qr{done: design \(docs/specs/cart-design\.md\), plan \(docs/plans/cart\.md\), build \(2 commit\(s\)\), review \(passed\)}, 'and it says what shows this');
};

subtest 'plugins: one question' => sub {
	my $other = repo('evidence-tests' => 1, 'spec-sync' => undef);
	write_file("$ENV{CLAUDE_CONFIG_DIR}/plugins/installed_plugins.json", JSON::PP->new->encode({ plugins => {
		(map { ("$_\@market" => [{ scope => 'user' }]) } 'superpowers', 'change-review', 'agent-retro'),
		'evidence-tests@market' => [{ scope => 'project', projectPath => "$HOME/elsewhere" }], 'spec-sync@market' => [{ scope => 'local', projectPath => $other }],
	} }));
	like(told($other, 'superpowers:brainstorming'), qr/missing here: evidence-tests \(stage proof; not installed: `claude plugin install evidence-tests\@market --scope local`\), spec-sync \(stage settle; installed, but off/, 'an install of another project does not count, one of this project does');
	write_file("$ENV{CLAUDE_CONFIG_DIR}/plugins/installed_plugins.json", JSON::PP->new->encode({ plugins => { map { ("$_\@market" => [{ scope => 'user' }]) } qw(superpowers evidence-tests change-review agent-retro) } }));
	my $dir = repo('evidence-tests' => 0, 'spec-sync' => undef, sdd => 1, tdd => 1);
	my $text = told($dir, 'superpowers:brainstorming');
	like($text, qr/evidence-tests \(stage proof; installed, but off: `claude plugin enable evidence-tests\@market --scope local`\)/, 'one that is off');
	like($text, qr/spec-sync \(stage settle; not installed: `claude plugin install spec-sync\@\S+ --scope local`\)/, 'one that is missing');
	like($text, qr/a second process .*: sdd, tdd\. .*claude plugin disable sdd\@market --scope local && claude plugin disable tdd\@market --scope local/, 'and those that do the same work');
	unlike(told($dir, 'superpowers:writing-plans'), qr/not installed/, 'only when a design begins');
	script($dir, 'decline', 'evidence-tests', 'rivals');
	$text = told($dir, 'superpowers:brainstorming');
	unlike($text, qr/evidence-tests \(stage|second process/, 'a no is kept');
	unlike($text, qr/spec-sync \(stage|has not been asked/, 'and what got no answer is not offered at every design');
	like((script($dir, 'status'))[0], qr/^Offered, without an answer: spec-sync\.$/m, 'but it is known');
	script($dir, 'decline', 'spec-sync');
	unlike((script($dir, 'status'))[0], qr/^Offered/m, 'until there is one');
	settings($dir, 'settings.local', superpowers => 1, 'change-review' => 0, sadd => 1);
	like(told($dir, 'superpowers:brainstorming'), qr/change-review \(stage review.*has not been asked/s, 'one that goes missing later is asked about');
	unlink "$ENV{CLAUDE_CONFIG_DIR}/plugins/installed_plugins.json";
};

done_testing();
