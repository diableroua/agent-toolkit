use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Sandbox;

# For which branch and how long a consent, or a stage that was begun, counts.

sub branch {
	my ($dir, $name, $lines, $from) = @_;
	git($dir, 'checkout', '-q', '-b', $name, $from // 'main');
	commit_file($dir, "$name.js", "1\n" x $lines) if $lines;
}
sub merging { my ($dir, $name) = @_; return asked($dir, "git checkout main && git merge $name") }

subtest 'given on the default branch' => sub {
	my $dir = repo();
	script($dir, 'leave-out', $_, 200, 'a trial') for qw(design plan review);
	later($dir, 100);
	branch($dir, 'cart', 100);
	like(merging($dir, 'cart'), qr/cart goes into main\. Left out before with a yes: design \(a trial\), plan \(a trial\), review \(a trial\)\./, 'it goes to the first branch made from there');
	git($dir, 'checkout', '-q', 'main');
	sleep 1;
	branch($dir, 'shop', 100);
	like(merging($dir, 'shop'), qr/without these stages: design, plan, review\. Confirm/, 'and not to the second');
	git($dir, 'checkout', '-q', 'main');
	commit_file($dir, 'direct.js', "1\n" x 100);
	branch($dir, 'late', 100);
	like(merging($dir, 'late'), qr/without these stages: design, plan, review\. Confirm/, 'nor to one made from a later commit');

	$dir = repo();
	script($dir, 'leave-out', $_, 200, 'a trial') for qw(design plan review);
	later($dir, 100);
	branch($dir, 'cart', 100);
	told($dir, 'superpowers:executing-plans');
	later($dir, 50);
	git($dir, 'checkout', '-q', 'main');
	git($dir, 'branch', '-D', 'cart');
	branch($dir, 'again', 100);
	like(merging($dir, 'again'), qr/without these stages: design, plan, review\. Confirm/, 'nor to a later one after the first is deleted');
};

subtest 'on the default branch itself' => sub {
	my $dir = repo();
	git($dir, 'init', '-q', '--bare', "$dir remote.git");
	git($dir, 'remote', 'add', 'origin', "$dir remote.git");
	git($dir, 'push', '-q', '-u', 'origin', 'main');
	commit_file($dir, 'a.js', "1\n");
	script($dir, 'leave-out', 'review', 5, 'a typo');
	like(asked($dir, 'git push'), qr/commits made on main are pushed\. Left out before with a yes: review \(a typo\)/, 'a consent holds for its commits');
	git($dir, 'push', '-q');
	commit_file($dir, 'b.js', "1\n");
	like(asked($dir, 'git push'), qr/without these stages: review\. Confirm/, 'and not for the next ones');

	git($dir, 'push', '-q');
	git($dir, 'checkout', '-q', '-b', 'cart');
	commit_file($dir, 'cart.js', "1\n" x 100);
	git($dir, 'checkout', '-q', 'main');
	claude_runs($dir, qw(merge --no-ff --no-edit cart));
	commit_file($dir, 'typo.js', "1\n");
	script($dir, 'leave-out', 'review', 5, 'a typo');
	like(asked($dir, 'git push'), qr/commits made on main are pushed\. Left out before with a yes: review \(a typo\)/, 'a merge that is settled does not count for the size');
	commit_file($dir, 'c.js', "1\n" x 9);
	like(asked($dir, 'git push'), qr/without these stages: review \(left out for up to 5 changed lines, now 10\)/, 'more commits on the default branch do');
};

subtest 'two branches at once' => sub {
	my $dir = repo();
	told($dir, 'superpowers:brainstorming');
	later($dir, 100);
	branch($dir, 'cart', 100);
	git($dir, 'checkout', '-q', 'main');
	sleep 1;
	branch($dir, 'shop', 100);
	unlike(merging($dir, 'cart'), qr/design/, 'a design begun on main is that of the first');
	like(merging($dir, 'shop'), qr/without these stages: design, plan, review/, 'the second has none');
};

subtest 'a stage begun in the main folder for a branch in a worktree' => sub {
	my $dir = repo();
	git($dir, 'worktree', 'add', '-q', "$dir tree", '-b', 'cart');
	commit_file("$dir tree", 'cart.js', "1\n" x 100);
	commit_file("$dir tree", 'docs/plans/cart.md', plan_text("\n$StageLink::Stages::MARK\n"));
	like(asked($dir, 'git merge cart'), qr/stages: proof, review/, 'before');
	sleep 1;
	told($dir, 'evidence-tests:prove');
	like(asked($dir, 'git merge cart'), qr/stages: review/, 'it counts for the only branch there is');
	git($dir, 'branch', 'shop');
	later($dir, -600);
	like(asked($dir, 'git merge cart'), qr/stages: proof, review/, 'where two could be meant it counts for none');
	my $repo = StageLink::Branch::open_repo($dir);
	is(StageLink::Branch::heir($repo, $_), '', 'neither of them') for grep { $_->{what} eq 'begun' } StageLink::Branch::notes($repo);
};

subtest 'up to the size that was agreed' => sub {
	my $dir = repo();
	branch($dir, 'cart', 1);
	script($dir, 'leave-out', 'review', 20, 'a typo');
	like(merging($dir, 'cart'), qr/Left out before with a yes: review \(a typo\)/, 'it holds');
	commit_file($dir, 'cart.test.js', "1\n" x 900);
	like(merging($dir, 'cart'), qr/Left out before with a yes: review/, 'also with many tests');
	commit_file($dir, 'more.js', "1\n" x 900);
	like(merging($dir, 'cart'), qr/without these stages: design, plan, review \(left out for up to 20 changed lines, now 901\)\. Confirm/, 'and not for 900 lines more');
	like((script($dir, 'status'))[0], qr/open: .*review \(left out for up to 20 changed lines, now 901\)/, 'the status says so');
	script($dir, 'leave-out', 'review', 1000, 'still no reader');
	like(merging($dir, 'cart'), qr/Left out before with a yes: review \(still no reader\)/, 'until it is agreed again');
};

subtest 'for its own branch' => sub {
	my $dir = repo();
	branch($dir, 'cart', 100);
	script($dir, 'leave-out', 'review', 1000, 'why');
	branch($dir, 'shop', 100, 'cart');
	like(merging($dir, 'shop'), qr/design, plan, review\. Confirm/, 'one that is made on top of it needs a yes of its own');
	git($dir, 'checkout', '-q', 'main');
	later($dir, 100);
	git($dir, 'branch', '-D', 'cart');
	branch($dir, 'cart', 100);
	like(merging($dir, 'cart'), qr/stages: design, plan, review/, 'and so does a new branch of an old name');
};

done_testing();
