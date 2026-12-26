use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Sandbox;

sub feature {
	my ($dir, $name) = @_;
	git($dir, 'checkout', '-q', '-b', $name);
	return commit_file($dir, "$name.js", "1\n" x 100);
}

subtest 'asks once before a merge, with what is missing' => sub {
	my $dir = repo();
	feature($dir, 'cart');
	git($dir, 'checkout', '-q', 'main');
	like(asked($dir, 'git merge cart'), qr/^stage-link: cart goes into main without these stages: design, plan, review\. Confirm/, 'a merge');
	my $answer = guard($dir, 'git merge cart');
	is($answer->{systemMessage}, $answer->{permissionDecisionReason}, 'change-review asks too, so the words also stand beside the one prompt');
	{ local $ENV{STAGE_LINK} = 'off'; is(asked($dir, 'git merge cart'), '', 'switched off') }

	reviewed($dir, 'failed', 'main', 'cart');
	like(asked($dir, 'git merge cart'), qr/design, plan, review \(its last result: failed\)\./, 'a failed review is none');
	reviewed($dir, 'passed', 'main', 'cart');
	$answer = guard($dir, 'git merge cart');
	like($answer->{permissionDecisionReason}, qr/without these stages: design, plan\./, 'a passed one counts');
	is($answer->{systemMessage}, undef, 'and then this is the only plugin that asks');
	git($dir, 'checkout', '-q', 'cart');
	commit_file($dir, 'more.js', "1\n");
	like(asked($dir, "git checkout main && git merge cart"), qr/design, plan, review\./, 'a commit after the review needs one');
};

subtest 'what counts as done' => sub {
	my $dir = repo();
	feature($dir, 'cart');
	commit_file($dir, 'docs/plans/cart.md', plan_text("\n$StageLink::Stages::MARK\n"));
	reviewed($dir, 'passed', 'main', 'cart');
	my $merge = 'git checkout main && git merge cart';
	like(asked($dir, $merge), qr/stages: proof\. /, 'a task marked in the plan needs its proof');
	reviewed($dir, 'passed', 'main', 'cart', 'evidence-tests/results.tsv');
	is(asked($dir, $merge), '', 'a result of evidence-tests');
	told($dir, 'evidence-tests:prove');
	reviewed($dir, 'failed', 'main', 'cart', 'evidence-tests/results.tsv');
	like(asked($dir, $merge), qr/stages: proof \(its last result: failed\)\. /, 'the last one failed: neither the passed one before nor that it was begun counts');
	reviewed($dir, 'passed', 'main', 'cart~', 'evidence-tests/results.tsv');
	reviewed($dir, 'failed', 'main', 'cart', 'evidence-tests/results.tsv');
	like(asked($dir, $merge), qr/proof \(its last result: failed\)/, 'nor does a passed one of an earlier commit');
	unlink "$dir/.git/evidence-tests/results.tsv";
	is(asked($dir, $merge), '', 'that it was begun is enough while it keeps no results');

	git($dir, 'checkout', '-q', '-b', 'typo', 'main');
	commit_file($dir, 'price.js', "export const price = 2;\n");
	like(asked($dir, 'git checkout main && git merge typo'), qr/typo goes into main without these stages: review\./, 'a small change needs no more than a review');
	commit_file($dir, $_, "1\n" x 200) for 'tests/price.js', 'price.test.js', 'package-lock.json', 'test_price.py';
	like(asked($dir, 'git checkout main && git merge typo'), qr/without these stages: review\./, 'tests and lock files do not make it a large one');
	commit_file($dir, "$_.js", "1\n") for qw(a b c);
	like(asked($dir, 'git checkout main && git merge typo'), qr/design, plan, review/, 'four files are not small');
};

subtest 'an edit of a document is no design and no plan' => sub {
	my $dir = repo();
	commit_file($dir, 'docs/spec.md', "# Spec\n");
	commit_file($dir, 'docs/guide.md', "We build with superpowers:executing-plans.\n");
	feature($dir, 'cart');
	commit_file($dir, 'docs/spec.md', "# Spec\n\nMore\n");
	commit_file($dir, 'docs/guide.md', "We build with superpowers:executing-plans.\n\n### Task 1\n");
	commit_file($dir, 'docs/how.md', "Use superpowers:executing-plans here.\n");
	like(asked($dir, 'git checkout main && git merge cart'), qr/stages: design, plan, review/, 'nor is a new one that only names the skill');
	commit_file($dir, 'docs/plans/cart.md', plan_text());
	like(asked($dir, 'git checkout main && git merge cart'), qr/stages: review/, 'a new plan with tasks is one, and it names its design');
};

subtest 'left out, or not there' => sub {
	my $dir = repo('change-review' => 0);
	feature($dir, 'cart');
	my $merge = 'git switch main && git merge cart';
	like(asked($dir, $merge), qr/stages: design, plan\. Not available: review \(change-review is not on here\)/, 'a missing plugin is named, not demanded');
	script($dir, 'leave-out', $_, 500, 'a trial') for qw(design plan);
	like(asked($dir, $merge), qr/^stage-link: cart goes into main\. Left out before with a yes: design \(a trial\), plan \(a trial\)\./, 'what was left out is shown once more, also when nothing else is missing');
	settings($dir, 'settings.local', superpowers => 1, 'change-review' => 1);
	like(asked($dir, $merge), qr/stages: review\. Left out before with a yes: design \(a trial\), plan \(a trial\)\./, 'in the same question');
	claude_runs($dir, 'checkout', 'main');
	claude_runs($dir, 'merge', '--no-ff', '--no-edit', 'cart');
	is(asked($dir, 'git push origin main'), '', 'and not after the merge');
};

subtest 'the settings of the repository that is merged' => sub {
	my $dir = repo();
	feature($dir, 'cart');
	my $merge = 'git switch main && git merge cart';
	settings('', 'settings', superpowers => 1, 'change-review' => 1);
	settings($dir, 'settings', superpowers => 1);
	settings($dir, 'settings.local', superpowers => 0);
	is(asked($dir, $merge), '', 'local before project and user');
	unlink "$dir/.claude/settings.local.json";
	like(asked($dir, $merge), qr/design, plan, review/, 'and all of them together say what is on');
	settings($dir, 'settings', superpowers => 1, 'change-review' => 0);
	like(asked($dir, $merge), qr/stages: design, plan\. Not available: review/, 'the project before the user');
	settings($dir, 'settings', superpowers => 1, 'change-review' => 1);

	my $other = repo(superpowers => undef, 'change-review' => undef, 'evidence-tests' => undef, 'spec-sync' => undef, 'agent-retro' => undef);
	feature($other, 'cart');
	git($other, 'checkout', '-q', 'main');
	is(asked($dir, "git -C '$other' merge cart"), '', 'another repository without an answer, from a session by the process');
	is(asked($dir, "cd '$other' && git push origin main"), '', 'nor after cd, although the user has Superpowers on everywhere');
	is(told($dir, 'superpowers:brainstorming', cwd => $other), '', 'nor when a stage begins there');
	ok(!-e "$other/.git/stage-link", 'and nothing is written into it');
	git($dir, 'checkout', '-q', 'main');
	like(asked($other, "git -C '$dir' merge cart"), qr/design, plan, review/, 'one by the process, from a session elsewhere');
	mkdir "$dir/sub";
	like(asked("$dir/sub", 'git merge cart'), qr/design, plan, review/, 'from a folder inside');
	settings('', 'settings');
};

subtest 'which branch counts' => sub {
	my $dir = repo();
	git($dir, 'branch', 'next');
	feature($dir, 'cart');
	git($dir, 'checkout', '-q', 'next');
	is(asked($dir, 'git merge cart'), '', 'a merge into another branch than the default one is no question');
	git($dir, 'checkout', '-q', 'main');
	git($dir, 'worktree', 'add', '-q', "$dir tree", 'cart');
	like(asked("$dir tree", 'cd "$MAIN" && git merge cart'), qr/design, plan, review/, 'a folder in a variable is taken for the main checkout in a worktree');
	like(asked("$dir tree", "git -C '$dir' merge cart"), qr/design, plan, review/, 'the folder of git -C');
	is(asked($dir, "git -C '$dir tree' merge main"), '', 'also when it is not the default branch there');

	my $own = repo();
	git($own, 'branch', '-m', 'main', 'work');
	feature($own, 'cart');
	like(asked($own, 'git checkout work && git merge cart'), qr/cart goes into work without/, 'a default branch with a name of its own: the one with the first commit');
	git($own, 'config', 'init.defaultBranch', 'cart');
	is(asked($own, 'git checkout work && git merge cart'), '', 'unless the configured one is there');
};

subtest 'a merge counts when it has happened' => sub {
	my $dir = repo();
	git($dir, 'init', '-q', '--bare', "$dir remote.git");
	git($dir, 'remote', 'add', 'origin', "$dir remote.git");
	is(asked($dir, 'git push -u origin main'), '', 'the first push of a repository');
	git($dir, 'push', '-q', '-u', 'origin', 'main');
	feature($dir, 'cart');
	for my $push ('git push origin cart:main', 'git push origin HEAD:main') {
		like(asked($dir, $push), qr/cart goes into main without/, "$push, " . ($_ ? 'once more after a no' : 'at first')) for 0, 1;
	}
	is(asked($dir, 'git push origin cart'), '', 'a branch pushed as itself');
	is(note($dir), '', 'a push leaves nothing in the record, as nobody knows yet whether it happens');
	git($dir, 'checkout', '-q', 'main');
	like(asked($dir, 'git merge --no-ff --no-edit cart'), qr/cart goes into main/, 'a merge');
	like(asked($dir, 'git push origin cart:main'), qr/cart goes into main/, 'after a no to it, the push asks');
	unlike(note($dir), qr/\tmerge\t/, 'and no merge is noted');
	is_deeply(guard($dir, 'git merge cart', hook_event_name => $_), {}, "after it: $_") for 'PostToolUse', 'PostToolUseFailure';
	unlike(note($dir), qr/\tmerge\t/, 'nor one that ended without a commit in main');
	git($dir, 'reset', '-q', '--hard', 'cart');
	like(asked($dir, 'git push'), qr/commits made on main are pushed without these stages: design, plan, review/, 'a branch brought in by reset is asked about at the push');
	guard($dir, 'git merge x', tool_use_id => 'another', hook_event_name => 'PostToolUse');
	like(asked($dir, 'git push'), qr/commits made on main/, 'also after another merge went through');
	git($dir, 'reset', '-q', '--hard', 'origin/main');
	git($dir, 'cherry-pick', 'cart');
	like(asked($dir, 'git push'), qr/commits made on main/, 'so is a cherry-pick');
	git($dir, 'reset', '-q', '--hard', 'origin/main');

	like(claude_runs($dir, qw(merge --no-ff --no-edit cart)), qr/cart goes into main/, 'a merge after a yes');
	like(note($dir), qr/\t-\tmerge\twithout design plan review$/m, 'is noted with what it lacked');
	is(asked($dir, 'git push'), '', 'and not asked about again');
	commit_file($dir, 'direct.js', "1\n");
	like(asked($dir, 'git push origin main'), qr/review/, 'a commit made on main is');
	git($dir, 'push', '-q', 'origin', 'main');
	git($dir, 'checkout', '-q', '--detach');
	git($dir, 'branch', '-D', 'cart');
	git($dir, 'checkout', '-q', '-b', 'cart');
	git($dir, 'commit', '-q', '--allow-empty', '-m', 'x');
	is(asked($dir, 'git checkout main && git merge origin/main'), '', 'what the remote default branch has is not brought in by a merge');
};

subtest 'a merge that was confirmed is not asked about at the push' => sub {
	my $fresh = sub {
		my $dir = repo();
		git($dir, 'init', '-q', '--bare', "$dir remote.git");
		git($dir, 'remote', 'add', 'origin', "$dir remote.git");
		git($dir, 'push', '-q', '-u', 'origin', 'main');
		git($dir, 'worktree', 'add', '-q', "$dir/.superpowers/tree", '-b', 'cart');
		commit_file("$dir/.superpowers/tree", 'price.js', "export const price = 3;\n" . "1\n" x 100);
		return $dir;
	};
	my $dir = $fresh->();
	my $command = 'git merge cart && npm test';
	like(asked($dir, $command), qr/cart goes into main/, 'a merge with tests behind it');
	git($dir, 'merge', '-q', 'cart');
	is_deeply(guard($dir, $command, hook_event_name => 'PostToolUseFailure'), {}, 'the tests fail');
	is(asked($dir, 'git push'), '', 'and the merge counts');

	$dir = $fresh->();
	$command = 'cd ../.. && git merge cart';
	like(asked("$dir/.superpowers/tree", $command), qr/cart goes into main/, 'from a worktree');
	git($dir, 'merge', '-q', 'cart');
	guard($dir, $command, hook_event_name => 'PostToolUse');
	is(asked($dir, 'git push'), '', 'the hook gets the folder after the command');

	$dir = $fresh->();
	my $elsewhere = repo(superpowers => 0);
	$command = "git -C '$dir' merge cart";
	like(asked($elsewhere, $command), qr/cart goes into main/, 'from another repository');
	git($dir, 'merge', '-q', 'cart');
	guard($elsewhere, $command, hook_event_name => 'PostToolUse');
	is(asked($dir, 'git push'), '', 'the one that is named counts');

	$dir = $fresh->();
	commit_file($dir, 'price.js', "export const price = 4;\n");
	git($dir, 'push', '-q');
	like(asked($dir, 'git merge cart'), qr/cart goes into main/, 'a merge with a conflict');
	eval { git($dir, 'merge', 'cart') };
	guard($dir, 'git merge cart', hook_event_name => 'PostToolUseFailure');
	like(asked($dir, 'git push origin cart:main'), qr/cart goes into main/, 'does not count before it is resolved');
	commit_file($dir, 'price.js', "export const price = 5;\n");
	is(asked($dir, 'git push'), '', 'and counts with the commit that resolves it');
};

subtest 'a build that is not finished' => sub {
	my $dir = repo();
	git($dir, 'worktree', 'add', '-q', "$dir tree", '-b', 'cart');
	my $tree = "$dir tree";
	commit_file($tree, 'docs/plans/2026-01-05-cart.md', plan_text() . "### Task 2: More\n");
	commit_file($tree, 'cart.js', "1\n" x 100);
	reviewed($dir, 'passed', 'main', 'cart');
	is(asked($dir, 'git merge cart'), '', 'no ledger');
	my $ledger = "$tree/.superpowers/sdd/2026-01-05-cart/progress.md";
	write_file($ledger, "# SDD ledger \xe2\x80\x94 plan: docs/plans/2026-01-05-cart.md\nTask 1: complete (x)\n");
	like(asked($dir, 'git merge cart'), qr/without these stages: build \(ledger .*tasks complete: 1 of 2\)/, 'from the main checkout, with the ledger in the worktree');
	write_file($ledger, "Task 1: complete (x)\n");
	like(asked($dir, 'git merge cart'), qr/without these stages: build/, 'a ledger that names no plan belongs to the branch of its folder');
	unlink $ledger;
	write_file("$dir/.superpowers/sdd/old/progress.md", "# SDD ledger \xe2\x80\x94 plan: docs/plans/old.md\nTask 1: complete (x)\n");
	is(asked($dir, 'git merge cart'), '', 'one of another plan says nothing about this branch');
	write_file("$dir/.superpowers/sdd/x/progress.md", "# SDD ledger \xe2\x80\x94 plan: C:\\project\\docs\\plans\\2026-01-05-cart.md\nTask 1: complete (x)\nTask 2: complete (y)\n");
	is(asked($dir, 'git merge cart'), '', 'all tasks are complete');
};

subtest 'a stage is left out by the user' => sub {
	my $dir = repo();
	my $script = "perl \"$PLUGIN/scripts/stage.pl\"";
	like(asked($dir, "$script leave-out plan 80 'one task'"), qr/leave out the stage plan of the next branch made from main, as long as it has at most 80 changed lines\? The reason given: one task\z/, 'on the default branch it is for the next one');
	git($dir, 'checkout', '-q', '-b', 'typo');
	my $answer = guard($dir, "$script leave-out plan 80 \"one obvious task\"");
	is($answer->{permissionDecision}, 'ask', 'the command is a question');
	is($answer->{permissionDecisionReason}, 'stage-link: leave out the stage plan of typo, as long as it has at most 80 changed lines? The reason given: one obvious task', 'with the size and the reason');
	is(guard($dir, $_)->{permissionDecision}, 'ask', "hidden: $_")
		for "cd x; $script status; $script leave-out plan 9 'why'", "bash -c \"perl $PLUGIN/scripts/stage.pl leave-out plan 9 why\"", "$script \$DO plan 9 why";
	like(asked($dir, "$script leave-out $_"), qr/^deny: stage-link: it is `/, "refused: $_") for 'plan "no size"', 'plan small "why"', 'plan 80';
	commit_file($dir, 'price.js', "export const price = 2;\n");
	is(guard($dir, "$script leave-out $_ 9 'small'")->{permissionDecision}, 'deny', "no question about $_, which a small change does not need") for qw(plan proof);
	is(guard($dir, "$script leave-out review 9 'small'")->{permissionDecision}, 'ask', 'but about the review');
	is(guard($dir, "$script $_")->{permissionDecision}, 'allow', "$_ needs no question") for 'status', 'decline spec-sync rivals';
	is_deeply(guard($dir, $_), {}, "left to the settings: $_")
		for "$script status; curl example.com", "$script decline spec-sync; curl example.com", "$script decline spec-sync && rm x", "$script decline spec-sync > x", "$script status \$(id)", 'perl "/tmp/scripts/stage.pl" status';
};

subtest 'the reviewer of Superpowers' => sub {
	my $dir = repo();
	my $prompt = "You are a Senior Code Reviewer with expertise in x";
	my $start = sub { return hook('guard', $_[0], hook_event_name => 'PreToolUse', tool_name => 'Agent', tool_input => { prompt => $_[1] // $prompt }) };
	my $answer = $start->($dir);
	is($answer->{permissionDecision}, 'deny', 'is refused');
	like($answer->{permissionDecisionReason}, qr/change-review:review/, 'and what to run is named');
	is_deeply($start->($dir, 'Review Task 1'), {}, 'the review of a task is not');
	is_deeply($start->($dir, 'You are a Senior Engineer. Run git merge x'), {}, 'nor another agent');
	is_deeply($start->(repo('change-review' => 0)), {}, 'nor without change-review');
	is_deeply($start->(repo(superpowers => 0)), {}, 'nor without the process');
};

subtest 'the ledger is kept' => sub {
	my $dir = repo();
	git($dir, 'worktree', 'add', '-q', "$dir tree", '-b', 'feature/cart');
	write_file("$dir tree/.superpowers/sdd/cart plan/progress.md", "Ruling: x\n");
	write_file("$dir/.superpowers/sdd/other/progress.md", "Ruling: other\n");
	is(asked($dir, 'rm notes.txt'), '', 'one file');
	ok(!-e "$dir/.git/stage-link", 'is no reason to look');
	is_deeply(guard($dir, "git worktree remove '$dir tree'"), {}, 'the command goes on');
	my $kept = "$dir/.git/stage-link/ledgers/feature-cart.cart plan.md";
	is(read_file($kept), "Ruling: x\n", 'and the ledger of that worktree is beside the record');
	is(read_file("$dir/.git/stage-link/ledgers/main.other.md"), "Ruling: other\n", 'with that of every other folder');
	write_file("$dir tree/.superpowers/sdd/cart plan/progress.md", "Ruling: x\nRuling: y\n");
	guard("$dir tree", 'Remove-Item -Recurse .superpowers', tool_name => 'PowerShell');
	is(read_file($kept), "Ruling: x\nRuling: y\n", 'the later state wins');
	for my $command ('rm -rf "$WORKSPACE"', 'git clean -fdx', 'rm .superpowers/sdd/x/progress.md') {
		unlink $kept;
		guard("$dir tree", $command, cwd => "$dir tree/.superpowers/sdd");
		ok(-e $kept, "also before: $command");
	}
	my $plain = repo(superpowers => 0);
	write_file("$plain/.superpowers/sdd/x/progress.md", "x\n");
	guard($plain, 'rm -rf .superpowers');
	ok(!-e "$plain/.git/stage-link", 'nothing is written in a repository without the process');
};

subtest 'does no harm' => sub {
	is_deeply(guard(repo(superpowers => $_), 'git merge x; rm -rf y'), {}, 'silent without the process') for 0, undef;
	my $dir = repo();
	is_deeply(guard($dir, $_), {}, "nothing to say: $_") for 'git merge --help', 'git', 'cd', 'gh';
	is_deeply(hook('guard', $dir, tool_name => 'Bash', tool_input => ['merge']), {}, 'a strange call');
	is_deeply(hook('guard', "$HOME", tool_name => 'Bash', tool_input => { command => 'git merge x' }), {}, 'outside git');
};

done_testing();
