use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Sandbox;

# The ways to write a merge. The parser is that of change-review, which tests it.
my $dir = repo();
git($dir, 'init', '-q', '--bare', "$dir remote.git");
git($dir, 'remote', 'add', 'origin', "$dir remote.git");
git($dir, 'push', '-q', '-u', 'origin', 'main');
git($dir, 'checkout', '-q', '-b', 'cart');
commit_file($dir, 'cart.js', "1\n" x 100);
git($dir, 'push', '-q', 'origin', 'cart');
git($dir, 'checkout', '-q', 'main');

my $stages = qr/cart goes into main without these stages: design, plan, review\./;
my $unread = qr/into main, and its commits cannot be read here, so no stage could be checked/;

subtest 'parser' => sub {
	my ($own, $source) = map { read_file($_) } "$PLUGIN/scripts/StageLink/Shell.pm", "$PLUGIN/../change-review/scripts/ChangeReview/Shell.pm";
	plan skip_all => 'change-review is not beside this plugin' if !defined $source;
	$own =~ s/^package .*//;
	$own =~ s/^# Copied from .*?^#\n//ms;
	$source =~ s/^package .*//;
	is($own, $source, 'the copy is the same as the one of change-review');
};

subtest 'on main' => sub {
	like(asked($dir, $_), $stages, $_) for (
		'git merge cart', 'git merge --no-ff -m "Bring the cart" cart', 'npm test && git merge cart', "git checkout main\ngit pull\ngit merge cart\n",
		"git -C '$dir' merge cart", 'git merge -m "$(cat <<\'EOF\'' . "\nBring it\nEOF\n)\" cart",
		'git checkout price.js && git merge cart', 'git checkout -- cart && git merge cart', q(bash -c 'git merge cart'), '"/c/Program Files/Git/cmd/git.exe" merge cart',
		'git pull . cart', 'git pull origin cart', 'git merge origin/cart', 'if true; then git merge cart; fi', 'git checkout cart && git checkout - && git merge cart',
		'/usr/bin/env git merge cart', 'timeout.exe 60 git merge cart', 'stdbuf -o L git merge cart', 'env -S "git merge cart"', '(( 3 > 2 )) && git merge cart', 'if (( 3 > 2 )) then git merge cart; fi', 'if [[ -f x ]] then git merge cart; fi', 'sudo -u root git merge cart',
	);
	like(asked($dir, '& "C:\Program Files\Git\cmd\git.exe" merge cart', tool_name => 'PowerShell'), $stages, 'PowerShell');
	like(asked($dir, $_), $unread, $_) for 'git merge "$(git rev-parse cart)"', 'git merge $BRANCH', 'git merge nowhere', 'git pull origin "$B"', 'cd /nowhere; git merge nowhere', 'git push origin "$(git rev-parse cart):main"';
	like(asked($dir, 'git commit -m x && git push'), qr/commits made on main are pushed.* This command makes one more commit first, which nothing could check/, 'a commit and its push in one command');
	is(asked($dir, $_), '', "silent: $_") for (
		'git status', 'git merge --abort', 'git merge-base main cart', 'echo "git merge cart"', '# git merge cart', "git commit -m 'then git merge cart'",
		'git push origin cart', 'git push', 'git checkout cart && git merge main', "cat > notes <<EOF\ngit merge cart\nEOF", 'git checkout -b hot main && git merge cart',
		'git switch -c hot && git merge cart', 'git checkout --detach && git merge cart', 'git pull', 'git pull origin main', 'git push origin --delete main', 'git push origin :main', 'git push --dry-run origin cart:main',
		'git merge origin/main', '(git checkout cart); git status',
	);
};

subtest 'on the branch' => sub {
	git($dir, 'checkout', '-q', 'cart');
	like(asked($dir, $_), $stages, $_) for 'git push origin HEAD:main', 'git push origin cart:refs/heads/main', 'git push origin +cart:main', 'git push origin "HEAD:$B"', 'cd "$MAIN" && git merge cart', 'git checkout main && git merge -';
	like(asked($dir, 'git commit -am x && git checkout main && git merge cart'), qr/cart goes into main without .* one more commit first/, 'a commit made on the way');
	reviewed($dir, 'passed', 'main', 'cart');
	script($dir, 'leave-out', $_, 100, 'why') for qw(design plan);
	like(asked($dir, 'git commit -am x && git checkout main && git merge cart'), qr/cart goes into main\. This command makes one more commit first/, 'also when the branch has all it needs');
	unlink "$dir/.git/stage-link/stages.tsv", "$dir/.git/change-review/reviews.tsv";
	is(asked($dir, $_), '', "silent: $_") for 'git push', 'git push -u origin "$(git branch --show-current)"', 'B=$(git rev-parse --abbrev-ref HEAD) && git push -u origin "$B"', 'git merge main', 'git commit -am x && git push',
		'git push -u origin "$BRANCH"', 'git push origin "feature/$X"', 'git push origin "HEAD:refs/heads/feature/$X"';
	like(asked($dir, 'git push origin "HEAD:ma$X"'), $stages, 'a target that could be main');
	git($dir, 'config', 'push.default', 'upstream');
	git($dir, 'branch', '-q', '--set-upstream-to=origin/main');
	like(asked($dir, 'git push'), $stages, 'a plain push of a branch that goes to main');
	git($dir, 'config', '--unset', 'push.default');
	git($dir, 'checkout', '-q', 'main');
};

subtest 'gh pr merge' => sub {
	my $tip = git($dir, 'rev-parse', 'cart');
	pull_request($tip, 'cart', 'main');
	like(asked($dir, $_), qr/cart \(pull request\) goes into main without these stages: design, plan, review\./, $_)
		for 'gh pr merge', 'gh pr merge 7 --squash', 'gh pr merge --subject "Bring it" 7', 'gh pr merge -R owner/name 7';
	unlike(read_file("$HOME/gh.log"), qr/Bring it/, 'the words of a subject are no pull request');
	like(read_file("$HOME/gh.log"), qr/^pr view 7 --repo owner\/name --json/m, 'the repository is handed on');
	like(asked($dir, 'gh pr merge $PR'), $unread, 'a pull request in a variable');
	is(asked($dir, $_), '', "silent: $_") for 'gh pr merge --help', 'gh pr merge 7 --disable-auto', 'gh pr view 7', 'gh pr create --title "gh pr merge"';
	git($dir, 'config', 'remote.origin.url', 'git@github.com:Owner/Name.git');
	like(asked($dir, 'gh pr merge 7 --repo owner/name'), qr/cart \(pull request\)/, 'this repository by name');
	is(asked($dir, 'gh pr merge 7 --repo owner/another'), '', 'another repository has settings of its own');
	pull_request($tip, 'cart', 'next');
	is(asked($dir, 'gh pr merge 7'), '', 'a pull request into another branch');
	pull_request('1' x 40, 'cart', 'main');
	like(asked($dir, 'gh pr merge 7'), qr/cart \(pull request\) goes into main, and its commits cannot be read here/, 'a commit that is not here');
	pull_request();
	like(asked($dir, 'gh pr merge 7'), qr/the pull request goes into main, and its commits cannot be read here/, 'no answer from GitHub');
};

done_testing();
