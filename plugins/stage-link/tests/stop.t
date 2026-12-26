use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Sandbox;

sub stop {
	my ($dir, $message, %more) = @_;
	my $answer = hook('stop', $dir, hook_event_name => 'Stop', stop_hook_active => JSON::PP::false, last_assistant_message => $message, background_tasks => [], %more);
	return $answer->{broken} // $answer->{additionalContext} // '';
}

sub feature {
	my $dir = repo();
	git($dir, 'checkout', '-q', '-b', 'cart');
	commit_file($dir, 'cart.js', "1\n" x 100);
	return $dir;
}

subtest 'reminds once' => sub {
	my $dir = feature();
	like(stop($dir, 'The cart is built.'), qr/next stage of branch cart, review \(change-review:review\), was neither begun nor offered\. It begins now/, 'after the build, of the review');
	is(stop($dir, 'The cart is built.'), '', 'not twice');
	reviewed($dir, 'passed', 'main', 'cart');
	like(stop($dir, 'The review found nothing.'), qr/merge \(superpowers:finishing-a-development-branch\)/, 'after the review, of the merge');
	is(stop($dir, 'The review found nothing.'), '', 'not twice either');
};

subtest 'silent' => sub {
	my $dir = feature();
	is(stop($dir, "Built. Shall I review it$_ Say yes or no."), '', 'when the user is asked something') for '?', "\x{FF1F}", "\x{061F}";
	is(stop($dir, 'Built.', stop_hook_active => JSON::PP::true), '', 'when it has already spoken in this turn');
	is(stop($dir, 'Built.', background_tasks => [{ id => 'x' }]), '', 'while agents are at work');
	is(stop($dir, 'Built.', agent_id => 'a1'), '', 'to an agent');
	is(stop($dir, 'Built. Next is change-review:review.'), '', 'when the next stage is named');
	is(stop($dir, 'Built.', last_assistant_message => undef), '', 'without a message');
	write_file("$dir/draft.js", "1\n");
	is(stop($dir, 'Halfway.'), '', 'while something is not committed');
	unlink "$dir/draft.js";
	commit_file($dir, 'docs/plans/cart.md', plan_text() . "### Task 2: More\n");
	write_file("$dir/.superpowers/sdd/cart/progress.md", "Task 1: complete (x)\n");
	is(stop($dir, 'One task is done.'), '', 'while the ledger has tasks left');
	reviewed($dir, 'passed', 'main', 'cart');
	is(stop($dir, 'One task is done and reviewed.'), '', 'also when what there is has passed a review');
	unlink "$dir/.git/change-review/reviews.tsv";
	git($dir, 'checkout', '-q', 'main');
	is(stop($dir, 'Built.'), '', 'on the default branch');
	git($dir, 'checkout', '-q', 'cart');
	settings($dir, 'settings.local', superpowers => 0);
	is(stop($dir, 'Built.'), '', 'without the process');
	settings($dir, 'settings.local', superpowers => 1, 'change-review' => 1);
	is(note($dir), '', 'and a silent one leaves no mark');
	write_file("$dir/.superpowers/sdd/cart/progress.md", "Task 1: complete (x)\nTask 2: complete (y)\n");
	like(stop($dir, 'Both are done.'), qr/review/, 'but not when all tasks are complete');
	told($dir, 'change-review:review');
	is(stop($dir, 'It is under review.'), '', 'nor about a stage that has begun');
};

subtest 'between design and build' => sub {
	my $dir = repo();
	git($dir, 'checkout', '-q', '-b', 'cart');
	commit_file($dir, 'docs/specs/cart-design.md', "Design\n" x 70);
	like(stop($dir, 'The design is approved and committed.'), qr/plan \(superpowers:writing-plans\).*has not said yes to the design yet, ask/, 'the plan is next, after a yes');
	commit_file($dir, 'docs/plans/cart.md', plan_text());
	like(stop($dir, 'The plan is committed.'), qr/build \(superpowers:subagent-driven-development\).*has not said yes to the plan yet, ask/, 'then the build, after a yes');
};

done_testing();
