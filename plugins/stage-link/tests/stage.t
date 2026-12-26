use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Sandbox;

my $dir = repo('spec-sync' => 0);
git($dir, 'checkout', '-q', '-b', 'cart');
commit_file($dir, 'cart.js', "1\n" x 100);

is((script($dir, 'status'))[0], "Branch cart: done: build (1 commit(s)); open: design, plan, review, merge.\n", 'status');
is((script($dir, 'leave-out', 'plan', 200, 'one task,', "in\tone file"))[1], 0, 'a stage is left out');
like(note($dir), qr/\tcart\t\w{40}\tplan\tleft out\tup to 200 lines: one task, in one file$/m, 'with its reason on one line');
like((script($dir, 'status'))[0], qr/left out: plan \(one task, in one file\); open: design, review, merge/, 'and the status says so');
for (['leave-out', 'plan'], ['leave-out', 'plan', 'why'], ['leave-out', 'plan', 'small', 'why'], ['leave-out', 'plan', 9, ' '], ['leave-out', 'lunch', 9, 'why'], ['leave-out', 'merge', 9, 'why'], ['decline'], ['decline', 'lunch'], []) {
	my ($out, $code) = script($dir, @$_);
	ok($code, "refused: stage.pl @$_");
}
is(() = note($dir) =~ /\n/g, 1, 'and nothing of that is kept');

git($dir, 'worktree', 'add', '-q', "$dir tree", '-b', 'other', 'main');
commit_file("$dir tree", 'other.js', "1\n" x 100);
like((script("$dir tree", 'status'))[0], qr/^Branch other: .*open: design, plan, review, merge/, 'a branch in another worktree has its own record');

subtest 'a review covers what it saw' => sub {
	my $repo = repo();
	git($repo, 'checkout', '-q', '-b', 'long');
	commit_file($repo, 'a.js', "1\n");
	commit_file($repo, 'b.js', "2\n");
	reviewed($repo, 'passed', 'HEAD~1', 'HEAD');
	like((script($repo, 'status'))[0], qr/open: review/, 'the last commit alone is not the branch');
	reviewed($repo, 'passed', 'main', 'HEAD~1');
	unlike((script($repo, 'status'))[0], qr/open: review/, 'two reviews can cover it together');
	git($repo, 'commit', '-q', '--amend', '-m', 'Other words');
	unlike((script($repo, 'status'))[0], qr/open: review/, 'the same files under another hash');
	git($repo, 'checkout', '-q', 'main');
	commit_file($repo, 'c.js', "3\n");
	git($repo, 'checkout', '-q', 'long');
	git($repo, 'merge', '-q', '-m', 'Bring main in', 'main');
	unlike((script($repo, 'status'))[0], qr/open: review/, 'a merge of the default branch adds nothing to review');
};

done_testing();
