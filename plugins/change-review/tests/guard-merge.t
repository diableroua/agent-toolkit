use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Sandbox;

my $dir = repo();
git($dir, 'checkout', '-q', '-b', 'feature');
my $feature = commit_file($dir, 'cart.js', "export const cart = [];\n", 'Add a cart');
git($dir, 'checkout', '-q', 'main');
my $short = substr $feature, 0, 10;

subtest 'asks on main' => sub {
	like(guard($dir, $_), qr/\Q$short\E goes into main with no passed review.*\/change-review:review/s, $_) for (
		'git merge feature',
		'git merge --no-ff -m "Bring the cart" feature',
		'npm test && git merge feature',
		"npm test\ngit merge feature",
		'if npm test; then git merge feature; fi',
		'FOO=1 git -c user.name=x merge feature',
		'bash -c "git merge feature"',
		'echo $(git merge feature)',
		"git merge -F - feature <<'EOF'\nBring the cart\nEOF",
		'git fetch origin; git merge feature 2>&1 | tail -5',
		'git push origin feature:main',
		'git push origin +refs/heads/feature:refs/heads/main',
		'/usr/bin/git merge feature',
	);
	like(guard($dir, 'git merge feature && git push'), qr/no passed review/, 'merge and push in one command');
	like(guard($dir, 'git merge $BRANCH'), qr/not known here/, 'a branch only the shell knows');
	like(guard($dir, 'if ($?) { git merge feature }', 'PowerShell'), qr/no passed review/, 'PowerShell block');
	like(guard($dir, "git merge -m \@'\nBring \"it\n'\@ feature", 'PowerShell'), qr/no passed review/, 'PowerShell here-string');
};

subtest 'silent when it does not apply' => sub {
	is(guard($dir, $_), '', $_) for (
		'git status', 'git push origin feature', 'git merge --abort', 'git push --dry-run origin feature:main',
		'git push origin --delete feature', 'git checkout feature && git merge main', 'git push',
		'git merge-base main feature', 'git stash push', 'git log --merges',
		'echo "git merge feature"', "echo 'then git push origin main'", 'grep -rn "git merge feature" docs',
		'echo done # git merge feature', 'git commit -m "Explain git merge feature; git push"',
		"git commit -F - <<'EOF'\nNow git merge feature\ngit merge feature\nEOF",
		"git commit -m \"\$(cat <<'EOF'\nDo not (yet\ngit merge feature\nEOF\n)\"",
		'gh pr view 3 --json mergeable', 'gh pr create --title "merge it" --body "git merge feature"',
	);
	is(guard("$dir/..", 'git merge feature'), '', 'outside a repository');
	is(guard($dir, 'git merge "feature'), guard($dir, 'git merge feature'), 'an unclosed quote does no harm');
	local $ENV{CHANGE_REVIEW_GUARD} = 'off';
	is(guard($dir, 'git merge feature'), '', 'switched off');
};

subtest 'the directory and branch of the command count' => sub {
	my $other = repo();
	like(guard($other, "git -C $dir merge feature"), qr/$short/, 'git -C');
	like(guard($other, "cd $dir && git merge feature"), qr/$short/, 'cd first');
	is(guard($dir, "(cd $other && git status); git push"), '', 'cd in a subshell ends with it');
	git($dir, 'checkout', '-q', 'feature');
	is(guard($dir, 'git merge main'), '', 'merge into a feature branch');
	like(guard($dir, 'git checkout main && git merge feature'), qr/$short/, 'branch changed in the command');
	like(guard($dir, 'git switch main; git merge -'), qr/not known here|$short/, 'previous branch');
	like(guard($dir, 'git push origin HEAD:main'), qr/$short/, 'HEAD pushed to main');
	is(guard($dir, 'git commit -qam x && git push origin feature'), '', 'new commit on a feature branch');
	like(guard($dir, 'git commit -qam x && git push origin HEAD:main'), qr/makes a new commit/, 'new commit pushed to main');
	like(guard($dir, 'git checkout -b fix && git push origin fix:main'), qr/$short/, 'branch made in the command');
	git($dir, 'checkout', '-q', 'main');
};

sub record {
	my ($repo, $status, $target) = @_;
	my ($out, $code) = run_script($repo, 'collect.pl', '', grep { defined } $target);
	die "collect.pl: $out" if $code;
	my ($material) = $out =~ /code-reviewer, exactly:\nMaterial: (.*)/;
	my ($said, $failed) = run_script($repo, 'record.pl', '', $status, $material);
	die "record.pl: $said" if $failed;
}

subtest 'a review lets its own commits through' => sub {
	record($dir, 'failed', 'feature');
	like(guard($dir, 'git merge feature'), qr/left serious findings open/, 'failed review');
	record($dir, 'passed', 'feature');
	is(guard($dir, 'git merge feature'), '', 'passed review');
	is(guard($dir, 'git merge feature && git push'), '', 'merge and push of reviewed work');
	is(git($dir, 'status', '--porcelain'), '', 'nothing is added to the project');

	commit_file($dir, 'other.js', "export {};\n", 'Other work');
	git($dir, 'push', '-q');
	git($dir, 'merge', '-q', '--no-ff', '-m', 'Merge', 'feature');
	is(guard($dir, 'git push'), '', 'the merge commit of a reviewed branch');
	is(guard($dir, 'git push origin main'), '', 'the same with names');

	git($dir, 'checkout', '-q', 'feature');
	my $more = substr commit_file($dir, 'cart.js', "export const cart = [1];\n", 'More'), 0, 10;
	git($dir, 'checkout', '-q', 'main');
	like(guard($dir, 'git merge feature'), qr/commit $more goes/, 'a commit after the review');
};

subtest 'content counts as well as hashes' => sub {
	my $repo = repo();
	write_file("$repo/tax.js", "export const tax = 2;\n");
	record($repo, 'passed', 'uncommitted');
	is(guard($repo, 'git add -A && git commit -m Tax && git push'), '', 'reviewed files, committed and pushed at once');
	git($repo, 'add', '-A');
	git($repo, 'commit', '-q', '-m', 'Tax');
	is(guard($repo, 'git push'), '', 'reviewed before the commit');
	git($repo, 'commit', '-q', '--amend', '-m', 'Tax, better said');
	is(guard($repo, 'git push'), '', 'only the message changed');
	commit_file($repo, 'tax.js', "export const tax = 3;\n");
	like(guard($repo, 'git push'), qr/commit \w+ goes/, 'one more commit');
};

subtest 'a review of part of a branch covers that part' => sub {
	my $repo = repo();
	git($repo, 'checkout', '-q', '-b', 'long');
	my $first = commit_file($repo, 'a.js', "1\n");
	commit_file($repo, 'b.js', "2\n");
	record($repo, 'passed', 'HEAD~1..HEAD');
	git($repo, 'checkout', '-q', 'main');
	like(guard($repo, 'git merge long'), qr/commit \Q@{[substr $first, 0, 10]}\E goes/, 'the first commit was never reviewed');
};

done_testing();
