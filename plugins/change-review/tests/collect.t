use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use File::Temp ();
use Test::More;
use Sandbox;
use ChangeReview::Copy ();

my $out = File::Temp->newdir;

# Runs the collector; returns its output and the two folders it made.
sub collect {
	my ($dir, @args) = @_;
	my ($text, $code) = run_script($dir, 'collect.pl', '', '--out', "$out", @args);
	my ($code_dir) = $text =~ /code-reviewer, exactly:\nMaterial: (.*)/;
	my ($request) = $text =~ /request-checker, exactly:\nMaterial: (.*)/;
	return { out => $text, exit => $code, code => $code_dir, request => $request };
}

my $dir = repo();
write_file("$dir/CLAUDE.md", "Prices are whole numbers.\n");
write_file("$dir/shop/README.md", "The shop.\n");
write_file("$dir/shop/cart.js", "export function total(items) {\n\treturn items.length;\n}\n");
git($dir, 'add', '-A');
git($dir, 'commit', '-q', '-m', 'Count items, fixes the empty cart');
git($dir, 'push', '-q');
git($dir, 'checkout', '-q', '-b', 'discount');
write_file("$dir/package-lock.json", "{}\n" x 500);
commit_file($dir, 'shop/cart.js', "export function total(items) {\n\treturn items.length + 1;\n}\n", 'SECRET-EXPLANATION of the author');

subtest 'the current branch' => sub {
	my $got = collect($dir);
	is($got->{exit}, 0) or diag $got->{out};
	like($got->{out}, qr/Target: branch discount\n.*Commits: 1\n  \w+ SECRET-EXPLANATION/s, 'target and commits for the main session');
	like($got->{out}, qr/Size: small \(2 changed lines in 2 file/, 'generated files do not count');
	my $change = read_file("$got->{code}/change.md");
	like($change, qr{\| shop/cart\.js \| changed \| 1 \| 1 \| 1 \|}, 'file with its size and its place in the diff');
	like($change, qr/package-lock\.json \| new \| 500 \| 0 \| generated, left out/, 'generated file is named');
	like($change, qr{Project rules\n\n- CLAUDE\.md\n- shop/README\.md\n}, 'rules at the root and beside the file');
	my ($root) = $change =~ /^Code: (.*)/m;
	like($root, qr{/change-review/copy-\w{8}\z}, 'a copy of the code outside the project');
	like(read_file("$root/shop/cart.js"), qr/length \+ 1/, 'with the reviewed files');
	ok(!-e "$root/.git", 'and without the history');
	my ($second) = $change =~ /^Second copy, for wrong versions: (.*)/m;
	isnt($second, $root, 'and a second one');
	is(read_file("$second/shop/cart.js"), read_file("$root/shop/cart.js"), 'with the same files');
	my $diff = read_file("$got->{code}/diff.patch");
	like($diff, qr/\+\treturn items\.length \+ 1;/, 'the diff');
	unlike($diff, qr/package-lock/, 'without generated files');
	like(read_file("$got->{code}/history.md"), qr/Wrote 1 of the lines changed here:\n> \w+ \S+ Count items, fixes the empty cart/, 'who wrote the replaced line');

	opendir my $list, $got->{code};
	my $all = join '', map { read_file("$got->{code}/$_") // '' } grep { !/^\./ } readdir $list;
	unlike($all, qr/SECRET-EXPLANATION|discount/, 'the code reviewer gets no word of the author, nor the branch name');
	unlike($all, qr/request-/, 'nor the way to the request');
	is(git($dir, 'status', '--porcelain'), '', 'nothing is added to the project');
};

subtest 'uncommitted changes' => sub {
	write_file("$dir/new file.js", "export {};\n");
	write_file("$dir/shop/cart.js", "export const total = 0;\n");
	git($dir, 'add', 'shop/cart.js');
	my $before = git($dir, 'status', '--porcelain');
	my $got = collect($dir, 'uncommitted');
	like(read_file("$got->{code}/diff.patch"), qr/export const total = 0.*|new file\.js/s);
	like(read_file("$got->{code}/change.md"), qr/new file\.js \| new/, 'untracked file');
	is(git($dir, 'status', '--porcelain'), $before, 'what is staged stays so');

	$got = collect($dir);
	like($got->{out}, qr/Uncommitted changes are not part/, 'a branch review says what it leaves out');
	my ($root) = read_file("$got->{code}/change.md") =~ /^Code: (.*)/m;
	like(read_file("$root/shop/cart.js"), qr/items\.length \+ 1/, 'and reads the committed files, not the edited ones');

	git($dir, 'reset', '-q', '--hard');
	git($dir, 'clean', '-fdq');
};

subtest 'installed dependencies' => sub {
	my $repo = repo();
	write_file("$repo/.gitignore", "node_modules/\n");
	write_file("$repo/packages/core/index.js", "module.exports = 'core';\n");
	commit_file($repo, 'web/app.js', "1\n");
	write_file("$repo/node_modules/left/index.js", "module.exports = 'left';\n");
	write_file("$repo/node_modules/\@scope/right/index.js", "module.exports = 'right';\n");
	# A workspace link of the project's own package.
	ChangeReview::Copy::make_links(ChangeReview::Git::native("$out") . "/setup", ["$repo/node_modules/core", "$repo/packages/core"]);
	ok(-e "$repo/node_modules/core/index.js", 'the workspace link of the test works') or return;
	write_file("$repo/web/app.js", "2\n");

	my $got = collect($repo, 'uncommitted');
	is($got->{exit}, 0) or return diag $got->{out};
	my $change = read_file("$got->{code}/change.md");
	like($change, qr/linked from the project: node_modules\n/, 'are named');
	my ($root) = $change =~ /^Code: (.*)/m;
	like(read_file("$root/node_modules/left/index.js"), qr/left/, 'can be loaded');
	like(read_file("$root/node_modules/\@scope/right/index.js"), qr/right/, 'also scoped ones');
	write_file("$root/packages/core/index.js", "changed\n");
	is(read_file("$root/node_modules/core/index.js"), "changed\n", 'a package of the project leads to the copy');
	is(read_file("$repo/packages/core/index.js"), "module.exports = 'core';\n", 'and not to the project');

	utime time - 5 * 86400, time - 5 * 86400, $root;
	collect($repo, 'uncommitted');
	ok(!-e $root, 'an old copy is removed');
	ok(!-e "$root.links", 'with its list of links');
	ok(-s "$repo/node_modules/$_/index.js", "the project keeps $_") for 'left', '@scope/right', 'core';
};

subtest 'links out of the repository' => sub {
	plan skip_all => 'needs symbolic links' if $^O =~ /cygwin|msys|MSWin/;
	my $repo = repo();
	write_file("$repo-private/key", 'secret');
	symlink "$repo-private", "$repo/out";
	symlink 'price.js', "$repo/in.js";
	write_file("$repo/new.js", "1\n");
	my ($root) = read_file(collect($repo, 'uncommitted')->{code} . '/change.md') =~ /^Code: (.*)/m;
	ok(!-l "$root/out", 'are not in the copy');
	ok(-l "$root/in.js", 'others are');
};

subtest 'a large change' => sub {
	my $repo = repo();
	write_file("$repo/long.js", "1;\n" x 401);
	my $out = collect($repo, 'uncommitted')->{out};
	like($out, qr/Size: large/, 'is named');
	my @prompts = $out =~ /code-reviewer, exactly:\nMaterial: (\S+)\nFocus: (.+)\n/g;
	is(scalar @prompts, 4, 'gets two code reviewers');
	is($prompts[0], $prompts[2], 'with the same material');
	isnt($prompts[1], $prompts[3], 'and different focus');
};

subtest 'history of many files' => sub {
	my $repo = repo();
	write_file("$repo/a$_.js", "1;\n" x 9) for 10 .. 40;
	commit_file($repo, 'zeta.js', "1;\n" x 9);
	git($repo, 'push', '-q');
	write_file("$repo/a$_.js", "2;\n" . "1;\n" x 8) for 11 .. 40;
	unlink "$repo/a10.js";
	write_file("$repo/zeta.js", "2;\n" x 9);
	my $got = collect($repo, 'uncommitted');
	my $history = read_file("$got->{code}/history.md");
	is(scalar(() = $history =~ /^## /mg), 30, 'thirty of them');
	like($history, qr/most replaced lines\.\n\n## zeta\.js/, 'the one with the most replaced lines first');
	unlike($history, qr/a10\.js/, 'a deleted file only when there is room');
	like($got->{out}, qr/Note: History covers only the 30/, 'and it is said');
};

subtest 'other targets' => sub {
	git($dir, 'checkout', '-q', 'main');
	like(collect($dir, 'discount')->{out}, qr/Target: discount\n.*Commits: 1/s, 'a branch that is not checked out');
	like(collect($dir, 'main..discount')->{out}, qr/Target: range main\.\.discount\n/, 'a range');
	my $none = collect($dir);
	is($none->{exit}, 1);
	like($none->{out}, qr/nothing to review/, 'nothing to review');
	like(collect($dir, 'no-such-branch')->{out}, qr/cannot find a branch or commit named no-such-branch/, 'unknown name');
	like(collect($dir, '--upload-pack=x')->{out}, qr/unknown option/, 'an option is not a target');
	commit_file($dir, 'price.js', "export const price = 2;\n");
	like(collect($dir)->{out}, qr/Target: branch main\n.*Commits: 1/s, 'unpushed commits on the default branch');
	git($dir, 'reset', '-q', '--hard', 'HEAD~1');

	my $fresh = File::Temp->newdir;
	git("$fresh", 'init', '-q');
	write_file("$fresh/first.js", "1\n");
	like(collect("$fresh")->{out}, qr/no commits yet/, 'a repository without commits');
	like(collect("$fresh", 'uncommitted')->{out}, qr/Size: small \(1 changed/, 'whose files can be reviewed');
};

subtest 'only the fixes after a review' => sub {
	git($dir, 'checkout', '-q', 'discount');
	my $first = collect($dir);
	write_file("$dir/shop/cart.js", "export function total(items) {\n\treturn items.length;\n}\n// fixed\n");
	my ($text) = run_script($dir, 'collect.pl', '', '--out', "$out", '--fixes', $first->{code});
	my ($folder) = $text =~ /Material: (.*)/;
	my $diff = read_file("$folder/diff.patch");
	like($diff, qr/-\treturn items\.length \+ 1;.*\+\/\/ fixed/s, 'from the reviewed state to the present one');
	unlike(read_file("$folder/change.md"), qr/package-lock/, 'without the rest of the change');
	is((read_file("$folder/state") =~ /^base\t(.*)/m)[0], (read_file("$first->{code}/state") =~ /^base\t(.*)/m)[0],
		'and is recorded from the base of the review');
	git($dir, 'reset', '-q', '--hard');
	git($dir, 'checkout', '-q', 'main');
	($text) = run_script($dir, 'collect.pl', '', '--out', "$out", '--fixes', $first->{code});
	like($text, qr/check that branch out first/, 'another branch is not taken for the fixes');
};

subtest 'a pull request' => sub {
	my $head = git($dir, 'rev-parse', 'discount');
	git($dir, 'push', '-q', 'origin', 'discount:refs/pull/7/head');
	git($dir, 'checkout', '-q', 'main');
	my $bin = File::Temp->newdir;
	write_file("$bin/pr.json", qq({"number":7,"title":"Discount","body":"AUTHOR-WORDS","url":"https://github.com/example/shop/pull/7",)
		. qq("baseRefName":"main","headRefOid":"$head","closingIssuesReferences":[{"number":3,"url":"https://github.com/example/shop/issues/3"}]}));
	write_file("$bin/issue.json", '{"number":3,"title":"Prices are too high","body":"Add a discount of one"}');
	write_file("$bin/gh", qq{#!/bin/sh\ncat "$bin/\$1.json"\n});
	chmod 0755, "$bin/gh";
	local $ENV{PATH} = "$bin:$ENV{PATH}";
	my $got = collect($dir, '#7');
	like($got->{out}, qr{Target: pull request #7\n.*Pull request: https://github.com/example/shop/pull/7}s) or diag $got->{out};
	my $request = read_file("$got->{request}/request.md");
	like($request, qr/Issue #3 that the pull request closes: Prices are too high\n\nAdd a discount of one/, 'the issue is a request');
	like($request, qr/written by the author of the change\n\nDiscount\n\nAUTHOR-WORDS/, 'the description is marked as the word of the author');
	unlike(read_file("$got->{code}/change.md"), qr/AUTHOR-WORDS|Prices are too high/, 'neither reaches the code reviewer');
	is(git($dir, 'branch', '--format=%(refname:short)'), "discount\nmain", 'no branch is left behind');
};

done_testing();
