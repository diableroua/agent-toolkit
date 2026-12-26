use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Sandbox;

sub guard {
	my ($dir, $command, %more) = @_;
	return hook('guard', $dir, hook_event_name => 'PreToolUse', tool_name => 'Bash', tool_input => { command => $command }, %more);
}

# The question about a command, '' when there is none.
sub asked {
	my $answer = guard(@_);
	return $answer->{broken} if $answer->{broken};
	return '' if !%$answer;
	return ($answer->{permissionDecision} eq 'ask' ? '' : "$answer->{permissionDecision}: ") . $answer->{permissionDecisionReason};
}

sub feature {
	my ($dir, $name) = @_;
	git($dir, 'checkout', '-q', '-b', $name);
	return commit_file($dir, "$name.js", "1\n" x 100);
}

subtest 'asks once before a merge, with what is missing' => sub {
	my $dir = repo();
	feature($dir, 'cart');
	git($dir, 'checkout', '-q', 'main');
	my $all = qr/^stage-link: cart goes into main without these stages: design, plan, review\. Confirm/;
	like(asked($dir, $_), $all, $_) for (
		'git merge cart', 'git merge --no-ff -m "Bring the cart" cart', "npm test && git merge cart", "git checkout main\ngit pull\ngit merge cart\n",
		"git -C '$dir' merge cart", 'git merge -m "$(cat <<\'EOF\'' . "\nBring it\nEOF\n)\" cart",
	);
	my $answer = guard($dir, 'git merge cart');
	is($answer->{systemMessage}, $answer->{permissionDecisionReason}, 'change-review asks too, so the words also stand beside the one prompt');
	is(asked($dir, $_), '', "silent: $_") for (
		'git status', 'git merge --abort', 'git merge-base main cart', 'echo "git merge cart"', '# git merge cart', "git commit -m 'then git merge cart'",
		'git push origin cart', 'git push', 'git checkout cart && git merge main', "cat > notes <<EOF\ngit merge cart\nEOF",
	);
	{ local $ENV{STAGE_LINK} = 'off'; is(asked($dir, 'git merge cart'), '', 'switched off') }

	reviewed($dir, 'failed', 'main', 'cart');
	like(asked($dir, 'git merge cart'), qr/design, plan, review\./, 'a failed review is none');
	reviewed($dir, 'passed', 'main', 'cart');
	$answer = guard($dir, 'git merge cart');
	like($answer->{permissionDecisionReason}, qr/without these stages: design, plan\./, 'a passed one counts');
	is($answer->{systemMessage}, undef, 'and then this is the only plugin that asks');
	git($dir, 'checkout', '-q', 'cart');
	commit_file($dir, 'more.js', "1\n");
	like(asked($dir, "cd \"\$MAIN\" && git checkout main && git merge cart"), qr/design, plan, review\./, 'a commit after the review needs one');
};

subtest 'what counts as done' => sub {
	my $dir = repo();
	feature($dir, 'cart');
	commit_file($dir, 'docs/plans/cart.md', plan_text("\n$StageLink::Stages::MARK\n"));
	reviewed($dir, 'passed', 'main', 'cart');
	git($dir, 'checkout', '-q', 'main');
	like(asked($dir, 'git merge cart'), qr/stages: proof\. /, 'a task marked in the plan needs its proof');
	reviewed($dir, 'passed', 'main', 'cart', 'evidence-tests/results.tsv');
	is(asked($dir, 'git merge cart'), '', 'a result of evidence-tests');
	unlink "$dir/.git/evidence-tests/results.tsv";
	git($dir, 'checkout', '-q', 'cart');
	told($dir, 'evidence-tests:prove');
	git($dir, 'checkout', '-q', 'main');
	is(asked($dir, 'git merge cart'), '', 'or that it was begun, while it keeps no results');

	git($dir, 'checkout', '-q', '-b', 'typo');
	commit_file($dir, 'price.js', "export const price = 2;\n");
	git($dir, 'checkout', '-q', 'main');
	like(asked($dir, 'git merge typo'), qr/typo goes into main without these stages: review\./, 'a small change needs no more than a review');
	git($dir, 'checkout', '-q', 'typo');
	commit_file($dir, "$_.js", "1\n") for qw(a b c);
	git($dir, 'checkout', '-q', 'main');
	like(asked($dir, 'git merge typo'), qr/design, plan, review/, 'four files are not small');
};

subtest 'left out, or not there' => sub {
	my $dir = repo('change-review' => 0);
	feature($dir, 'cart');
	like(asked($dir, 'git switch main && git merge cart'), qr/stages: design, plan\. Not available: review \(change-review is not on here\)/, 'a missing plugin is named, not demanded');
	script($dir, 'leave-out', $_, 'a trial') for qw(design plan);
	is(asked($dir, 'git switch main && git merge cart'), '', 'what the user left out is not asked again');
	settings($dir, 'settings.local', superpowers => 1, 'change-review' => 1);
	like(asked($dir, 'git switch main && git merge cart'), qr/stages: review\. Left out before with a yes: design \(a trial\), plan \(a trial\)\./, 'but it is named when something else is');
};

subtest 'the settings nearest to the project count' => sub {
	my $dir = repo();
	feature($dir, 'cart');
	settings('', 'settings', superpowers => 1, 'change-review' => 1);
	settings($dir, 'settings', superpowers => 1);
	settings($dir, 'settings.local', superpowers => 0);
	is(asked($dir, 'git switch main && git merge cart'), '', 'local before project and user');
	unlink "$dir/.claude/settings.local.json";
	like(asked($dir, 'git switch main && git merge cart'), qr/design, plan, review/, 'and all of them together say what is on');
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
	settings("$dir tree", 'settings.local', superpowers => 1, 'change-review' => 1);
	like(asked("$dir tree", 'cd "$MAIN" && git merge cart'), qr/design, plan, review/, 'a folder in a variable is taken for the main checkout in a worktree');
	git($dir, 'worktree', 'remove', '--force', "$dir tree");

	git($dir, 'checkout', '-q', '-b', 'shop', 'main');
	told($dir, 'superpowers:brainstorming');
	(my $old = note($dir)) =~ s/^(\d+)/$1 - 100/gme;
	write_file("$dir/.git/stage-link/stages.tsv", $old);
	git($dir, 'checkout', '-q', 'main');
	git($dir, 'branch', '-D', 'shop');
	feature($dir, 'shop');
	like(asked($dir, 'git switch main && git merge shop'), qr/stages: design, plan, review/, 'a stage of a deleted branch is not one of a new branch of that name');
};

subtest 'a push of what a merge has settled' => sub {
	my $dir = repo();
	git($dir, 'init', '-q', '--bare', '../remote.git');
	git($dir, 'remote', 'add', 'origin', '../remote.git');
	git($dir, 'push', '-q', '-u', 'origin', 'main');
	feature($dir, 'cart');
	like(asked($dir, 'git push origin HEAD:main'), qr/cart goes into main without/, 'a branch pushed into main');
	is(asked($dir, 'git push origin cart'), '', 'a branch pushed as itself');
	unlink "$dir/.git/stage-link/stages.tsv";
	git($dir, 'checkout', '-q', 'main');
	git($dir, 'merge', '-q', '--no-ff', '-m', 'Merge', 'cart');
	like(asked($dir, 'git push'), qr/main goes into main without|without these stages/, 'a merge that nobody asked about');
	unlink "$dir/.git/stage-link/stages.tsv";
	git($dir, 'reset', '-q', '--hard', 'origin/main');
	asked($dir, 'git merge --no-ff cart');
	git($dir, 'merge', '-q', '--no-ff', '-m', 'Merge', 'cart');
	is(asked($dir, 'git push'), '', 'one that was confirmed is not asked about again');
	commit_file($dir, 'direct.js', "1\n");
	like(asked($dir, 'git push origin main'), qr/review/, 'a commit made on main is');
};

subtest 'a stage is left out by the user' => sub {
	my $dir = repo();
	my $script = "perl \"$PLUGIN/scripts/stage.pl\"";
	my $answer = guard($dir, "$script leave-out plan \"one obvious task\"");
	is($answer->{permissionDecision}, 'ask', 'the command is a question');
	is($answer->{permissionDecisionReason}, 'stage-link: leave out the stage plan? The reason given: one obvious task', 'with the reason');
	is(guard($dir, "cd x; $script status; $script leave-out plan 'why'")->{permissionDecision}, 'ask', 'hidden among others too');
	git($dir, 'checkout', '-q', '-b', 'typo');
	commit_file($dir, 'price.js', "export const price = 2;\n");
	is(guard($dir, "$script leave-out $_ 'small'")->{permissionDecision}, 'deny', "no question about $_, which a small change does not need") for qw(plan proof);
	is(guard($dir, "$script leave-out review 'small'")->{permissionDecision}, 'ask', 'but about the review');
	is(guard($dir, "$script $_")->{permissionDecision}, 'allow', "$_ needs no question") for 'status', 'decline spec-sync rivals';
	is_deeply(guard($dir, $_), {}, "left to the settings: $_") for "$script status; curl example.com", "$script status \$(id)", 'perl "/tmp/scripts/stage.pl" status';
};

subtest 'the reviewer of Superpowers' => sub {
	my $dir = repo();
	my $prompt = "You are a Senior Code Reviewer with expertise in x";
	my $answer = hook('guard', $dir, hook_event_name => 'PreToolUse', tool_name => 'Agent', tool_input => { prompt => $prompt });
	is($answer->{permissionDecision}, 'deny', 'is refused');
	like($answer->{permissionDecisionReason}, qr/change-review:review/, 'and what to run is named');
	is_deeply(hook('guard', $dir, hook_event_name => 'PreToolUse', tool_name => 'Agent', tool_input => { prompt => 'Review Task 1' }), {}, 'the review of a task is not');
	is_deeply(hook('guard', repo('change-review' => 0), hook_event_name => 'PreToolUse', tool_name => 'Agent', tool_input => { prompt => $prompt }), {}, 'nor without change-review');
	is_deeply(hook('guard', repo(superpowers => 0), hook_event_name => 'PreToolUse', tool_name => 'Agent', tool_input => { prompt => $prompt }), {}, 'nor without the process');
};

subtest 'the ledger is kept' => sub {
	my $dir = repo();
	git($dir, 'checkout', '-q', '-b', 'feature/cart');
	write_file("$dir/.superpowers/sdd/cart plan/progress.md", "Ruling: x\n");
	is_deeply(guard($dir, 'rm -rf "$WORKSPACE"', cwd => "$dir/.superpowers/sdd"), {}, 'the command goes on');
	my $kept = "$dir/.git/stage-link/ledgers/feature-cart.cart plan.md";
	is(read_file($kept), "Ruling: x\n", 'and the ledger is beside the record');
	write_file("$dir/.superpowers/sdd/cart plan/progress.md", "Ruling: x\nRuling: y\n");
	guard($dir, 'Remove-Item -Recurse .superpowers', tool_name => 'PowerShell');
	is(read_file($kept), "Ruling: x\nRuling: y\n", 'the later state wins');
	unlink $kept;
	guard($dir, 'git worktree remove ../x');
	ok(-e $kept, 'also before a worktree goes');
};

subtest 'one part of a command for each run' => sub {
	my $dir = repo();
	feature($dir, 'cart');
	git($dir, 'checkout', '-q', 'main');
	my $command = 'git merge cart && rm -rf x && perl y && gh pr view';
	is_deeply([map { guard($dir, $command, part => $_)->{permissionDecision} // '' } qw(git rm perl gh)], ['ask', '', '', ''], 'the merge is asked about once');
	is(() = note($dir) =~ /\tmerge\t/g, 1, 'and noted once');
};

subtest 'does no harm' => sub {
	is_deeply(guard(repo(superpowers => $_), 'git merge x; rm -rf y'), {}, 'silent without the process') for 0, undef;
	my $dir = repo();
	is_deeply(guard($dir, $_), {}, "nothing to say: $_") for 'git merge "x', 'git merge $BRANCH', 'cd /nowhere && git merge x', 'git merge nowhere', 'gh pr merge';
	is_deeply(hook('guard', $dir, tool_name => 'Bash', tool_input => ['merge']), {}, 'a strange call');
};

done_testing();
