use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Cwd ();
use Digest::MD5 ();
use File::Temp ();
use Test::More;
use Sandbox;
use ChangeReview::Copy ();
use ChangeReview::Git ();

# The copies for a review have dependencies of their own: whatever a package
# manager or a tool writes there, the project stays byte for byte as it was.

my $out = File::Temp->newdir;
my $windows = $ChangeReview::Copy::WINDOWS;

sub collect {
	my ($dir, @args) = @_;
	my ($text, $code) = run_script($dir, 'collect.pl', '', '--out', "$out", @args);
	my ($material) = $text =~ /^Material: (.*code-.*)/m or die $text;
	my $change = read_file("$material/change.md");
	my ($first) = $change =~ /^Code: (.*)/m;
	my ($second) = $change =~ /^Second copy, for wrong versions: (.*)/m;
	return { out => $text, material => $material, change => $change, first => $first, second => $second };
}

# Every file with its content and every link with its target, .git left out.
sub everything {
	my ($dir) = @_;
	my %is;
	my @queue = ('');
	while (defined(my $folder = shift @queue)) {
		opendir my $list, "$dir$folder" or die "$dir$folder: $!";
		for my $name (grep { !/^\.\.?\z/ && $_ ne '.git' } readdir $list) {
			my $path = "$folder/$name";
			if (-l "$dir$path") { $is{$path} = 'link ' . readlink "$dir$path" }
			elsif (-d _) { $is{$path} = 'folder'; push @queue, $path }
			else { $is{$path} = Digest::MD5::md5_hex(read_file("$dir$path")) . ' ' . (stat _)[9] }
		}
	}
	return \%is;
}

# Links of a copy that lead anywhere but into these folders.
sub leading_out {
	my ($copy, @own) = @_;
	my $is = everything($copy);
	return grep {
		my $path = $_;
		$is->{$path} =~ /^link (.*)/s && do { my $to = $1; !grep { defined ChangeReview::Copy::inside($_, substr($path, 1), $to) } @own };
	} sort keys %$is;
}

sub link_to { ChangeReview::Copy::make_links(ChangeReview::Git::native("$out") . '/setup', ["$_[0]", "$_[1]"]) }

subtest 'a workspace whose links are in every folder' => sub {
	my $repo = repo();
	write_file("$repo/.gitignore", "node_modules/\n");
	write_file("$repo/packages/core/index.js", "module.exports = 'core';\n");
	write_file("$repo/packages/web/index.js", "1\n");
	commit_file($repo, 'web/app.js', "1\n");
	my $store = "$repo/node_modules/.pnpm/left\@1.0.0/node_modules/left";
	write_file("$store/index.js", "module.exports = 'left';\n");
	(my $back = $repo) =~ s{/}{\\}g;
	(my $twice = $back) =~ s{\\}{\\\\}g;
	write_file("$repo/node_modules/.modules.yaml", qq({"virtualStoreDir": "$twice\\\\node_modules\\\\.pnpm", "near": "$twice-two"}));
	write_file("$repo/node_modules/.bin/left", "exec $repo/node_modules/left/cli.js\n");
	write_file("$repo/node_modules/.bin/left.cmd", "SET P=$back\\node_modules\\left\n");
	write_file("$repo/node_modules/.vite/deps.json", "cache\n");
	write_file("$repo-elsewhere/index.js", "secret\n");
	write_file("$repo/packages/web/node_modules/.bin/tool", "tool\n");
	link_to("$repo/node_modules/left", $store);
	link_to("$repo/packages/web/node_modules/core", "$repo/packages/core");
	link_to("$repo/packages/web/node_modules/elsewhere", "$repo-elsewhere");
	ok(-e "$repo/packages/web/node_modules/core/index.js" && -e "$repo/packages/web/node_modules/elsewhere/index.js", 'the links of the test work') or return;
	write_file("$repo/web/app.js", "2\n");
	my $before = everything($repo);

	my $got = collect($repo, 'uncommitted');
	like($got->{change}, qr{in the copy: node_modules, packages/web/node_modules\n}, 'are named');
	for my $name ('first', 'second') {
		my $copy = $got->{$name};
		is_deeply([leading_out($copy, $got->{first}, $copy)], [], "$name copy: no link leaves the copies");
		ok(!-l "$copy/$_" && -d "$copy/$_", "$name copy: $_ is its own") for
			'node_modules', 'node_modules/.bin', 'packages/web/node_modules', 'packages/web/node_modules/.bin';
		like(read_file("$copy/node_modules/left/index.js"), qr/left/, "$name copy: a package can be loaded");
		write_file("$copy/packages/core/index.js", "changed in $name\n");
		is(read_file("$copy/packages/web/node_modules/core/index.js"), "changed in $name\n", "$name copy: a package of the project is the one of the copy");
		ok(!-e "$copy/packages/web/node_modules/elsewhere", "$name copy: a package outside the project is left out");
		ok(!-e "$copy/node_modules/.vite", "$name copy: no caches");
		unlike(read_file("$copy/node_modules/.bin/$_"), qr/\Q$repo\E|\Q$back\E/, "$name copy: $_ does not name the project") for 'left', 'left.cmd';
	}
	my $state = read_file("$got->{first}/node_modules/.modules.yaml");
	(my $new = $got->{first}) =~ s{/}{\\\\}g;
	like($state, qr/"virtualStoreDir": "\Q$new\E\\\\node_modules/, 'the state file names the copy') if $windows;
	like($state, qr/\Q$twice\E-two/, 'and leaves a longer name alone');
	write_file("$got->{first}/node_modules/$_", "overwritten\n") for '.bin/left', '.modules.yaml', 'left/index.js';
	is_deeply(everything($repo), $before, 'writing into the copy never reaches the project');

	# What is outside survives even a link that a tool has made.
	link_to("$got->{first}/packages/out", "$repo-elsewhere");
	utime time - 5 * 86400, time - 5 * 86400, $got->{first};
	collect($repo, 'uncommitted');
	for (1 .. 60) { last if !-e $got->{first}; sleep 1 }
	ok(!-e $got->{first}, 'an old copy is removed');
	is(read_file("$repo-elsewhere/index.js"), "secret\n", 'but not what a link in it leads to');
	is_deeply(everything($repo), $before, 'nor anything of the project');
};

subtest 'the check of the fixes' => sub {
	my $repo = repo();
	commit_file($repo, '.gitignore', "node_modules/\n");
	write_file("$repo/node_modules/left/index.js", "1\n");
	write_file("$repo/price.js", "2\n");
	my $got = collect($repo, 'uncommitted');
	write_file("$repo/price.js", "3\n");
	my $fixes = collect($repo, '--fixes', $got->{material});
	is_deeply([leading_out($fixes->{first}, $got->{first}, $fixes->{first})], [], 'borrows from the copy of the review');
	is(read_file("$fixes->{first}/node_modules/left/index.js"), "1\n", 'the same packages');
	write_file("$repo/node_modules/left/index.js", "newer\n");
	$fixes = collect($repo, '--fixes', $got->{material});
	is(read_file("$fixes->{first}/node_modules/left/index.js"), "newer\n", 'or copies again what was installed since');
	is_deeply([leading_out($fixes->{first}, $fixes->{first})], [], 'without links to anywhere');
	git($repo, 'checkout', '-q', 'price.js');
	write_file("$repo/notes.md", "words\n");
	like(collect($repo, 'uncommitted')->{change}, qr/in the copy: none/, 'a change of documents needs none');
};

subtest 'too much to copy' => sub {
	my $repo = repo();
	commit_file($repo, '.gitignore', "node_modules/\n");
	write_file("$repo/node_modules/left/index.js", "1\n");
	write_file("$repo/node_modules/left/$_.js", "1\n") for 1 .. 5;
	{
		local $ChangeReview::Copy::MOST_FILES = 3;
		like(ChangeReview::Copy::copy_dependencies($repo, "$out", ['node_modules'], ChangeReview::Copy::walk($repo, ['node_modules'])),
			qr/more than 3 files/, 'nothing is copied');
	}
	ok(!-e "$out/node_modules", 'nor linked');
	local $ChangeReview::Copy::MOST_BYTES = 5;
	like(ChangeReview::Copy::copy_dependencies($repo, "$out", ['node_modules'], ChangeReview::Copy::walk($repo, ['node_modules'])),
		qr/they take/, 'the same for the size');
};

subtest 'what changed in the project meanwhile' => sub {
	my $repo = repo();
	commit_file($repo, '.gitignore', "node_modules/\n");
	commit_file($repo, 'pnpm-lock.yaml', "1\n");
	git($repo, 'push', '-q');
	write_file("$repo/node_modules/.bin/tool", "run tool\n");
	write_file("$repo/node_modules/left/index.js", "1\n");
	write_file("$repo/price.js", "2\n");
	my $got = collect($repo, 'uncommitted');
	my $record = sub { my ($said, $code) = run_script($repo, 'record.pl', '', @_); return "$code: $said" };
	like($record->('check', $got->{material}), qr/^0: The review left the project as it was\.\n\z/, 'nothing');

	write_file("$repo/price.js", "3\n");
	write_file("$repo/mine.js", "about /tmp/change-review/copy-abcd1234\n");
	write_file("$repo/node_modules/.vite/deps.json", "cache of a running server\n");
	my $said = $record->('check', $got->{material});
	like($said, qr/^0: .*left the project as it was.*edited 2 file\(s\).*  mine\.js\n  price\.js\n/s, 'the edits of the user are not damage');

	write_file("$repo/node_modules/left/index.js", "a newer version\n");
	like($record->('passed', $got->{material}), qr/^3: THE INSTALLED DEPENDENCIES CHANGED.*ask the user.*left\/index\.js.*Not recorded/s,
		'an install during the review is a question, not a verdict');
	like($record->('passed', $got->{material}, '--explained'), qr/Recorded as passed/, 'which the user can answer');

	my ($name) = $got->{first} =~ m{([^/]+)\z};
	write_file("$repo/node_modules/.bin/tool", "run C:\\Temp\\change-review\\$name\\tool\n");
	$said = $record->('passed', $got->{material}, '--explained');
	like($said, qr/^3: THE REVIEW CHANGED THE PROJECT.*\n  node_modules\/\.bin\/tool\n.*Not recorded/s,
		'a launcher that names a copy is damage, whatever is claimed');
	like($said, qr/To repair, remove these dependency folders and install again.*even with --force.*Remove the links first and follow none.*\n +node_modules\n.*Run pnpm install\./s,
		'and the repair begins with removing the folders');
	like($record->('failed', $got->{material}), qr/^0: Recorded as failed/, 'the outcome can still be recorded as failed');

	write_file("$repo/node_modules/.bin/tool", "run tool\n");
	write_file("$repo/price.js", "from $got->{first}\n");
	like($record->('check', $got->{material}), qr/^3: THE REVIEW CHANGED THE PROJECT.*  price\.js\n.*restore/s, 'the same in a source file');
	unlink "$got->{material}.project";
	like($record->('passed', $got->{material}), qr/^3: PROJECT NOT COMPARED/, 'without the state before there is no pass');
};

# Links deep in the folders lead elsewhere while every file stays the same.
subtest 'a nested link of the project is turned' => sub {
	my $repo = repo();
	commit_file($repo, '.gitignore', "node_modules/\n");
	my $deep = 'node_modules/.pnpm/node_modules/@shop/left';
	my $package = 'node_modules/.pnpm/left@1.0.0/node_modules/left';
	write_file("$repo/$package/index.js", "1\n");
	write_file("$repo/node_modules/.pnpm/node_modules/\@shop/.keep", '');
	link_to("$repo/$deep", "$repo/$package");
	write_file("$repo/price.js", "2\n");
	my $got = collect($repo, 'uncommitted');
	my $check = sub { my ($said, $code) = run_script($repo, 'record.pl', '', 'check', $got->{material}); return "$code: $said" };
	like($check->(), qr/^0: The review left/, 'nothing yet');
	my $turn = sub { unlink "$repo/$deep" or rmdir "$repo/$deep"; link_to("$repo/$deep", $_[0]) };

	$turn->("$got->{first}/$package");
	is(read_file("$repo/$deep/index.js"), "1\n", 'the same content through the link');
	like($check->(), qr/^3: THE REVIEW CHANGED THE PROJECT.*\n  \Q$deep\E\n/s, 'into a copy: damage');
	like(collect($repo, 'uncommitted')->{out}, qr/Note: BEFORE this review 1 link.*\Q$deep\E.*remove these dependency folders/s, 'which the next review sees at its start');

	write_file("$repo-other/index.js", "1\n");
	$turn->("$repo-other");
	like($check->(), qr/^3: THE INSTALLED DEPENDENCIES CHANGED.*\n  \Q$deep\E\n/s, 'elsewhere: a question');
	$turn->("$repo/$package");
	like($check->(), qr/^0: /, 'turned back: nothing');

	ChangeReview::Copy::remove_folder("$repo/node_modules");
	link_to("$repo/node_modules", "$got->{first}/node_modules");
	like($check->(), qr/^3: THE REVIEW CHANGED THE PROJECT.*\n  node_modules\n/s, 'the folder itself');
	unlink "$repo/node_modules" or rmdir "$repo/node_modules";
};

# The case that once went wrong: pnpm ran in the copy, decided to link anew and
# wrote launchers of the copy into the project.
subtest 'pnpm runs and relinks in the copy' => sub {
	my $version = `pnpm --version 2>&1`;
	plan skip_all => 'needs pnpm' if ($version // '') !~ /^\d+\.\d/;
	my $repo = repo();
	write_file("$repo/.gitignore", "node_modules/\n");
	write_file("$repo/pnpm-workspace.yaml", "packages:\n  - 'packages/*'\n  - 'tools/*'\nverifyDepsBeforeRun: install\n");
	write_file("$repo/package.json", '{"name":"root","private":true,"devDependencies":{"teller":"file:./vendored/teller"}}');
	write_file("$repo/vendored/teller/package.json", '{"name":"teller","version":"1.0.0","bin":{"teller":"cli.js"},"dependencies":{"bell":"file:../bell"}}');
	write_file("$repo/vendored/bell/package.json", '{"name":"bell","version":"1.0.0"}');
	write_file("$repo/vendored/teller/cli.js", "#!/usr/bin/env node\nconsole.log('teller in ' + process.cwd());\n");
	write_file("$repo/tools/check/package.json", '{"name":"@shop/check","version":"1.0.0","bin":{"check":"cli.js"}}');
	write_file("$repo/tools/check/cli.js", "#!/usr/bin/env node\nconsole.log('check in ' + process.cwd());\n");
	write_file("$repo/packages/$_/package.json",
		qq({"name":"\@shop/$_","version":"1.0.0","devDependencies":{"\@shop/check":"workspace:*","teller":"file:../../vendored/teller"}})) for 'cart', 'price';
	my $home = Cwd::getcwd();
	chdir $repo;
	my $said = `pnpm install --offline --ignore-scripts 2>&1`;
	chdir $home;
	ok(-e "$repo/packages/cart/node_modules/.bin/check" && -e "$repo/node_modules/.bin/teller", 'the workspace is installed') or return diag $said;
	my $deep = 'node_modules/.pnpm/node_modules/bell';
	ok(-l "$repo/$deep", 'with a link deep inside') or return;
	commit_file($repo, 'packages/cart/index.js', "1\n");
	write_file("$repo/packages/cart/index.js", "2\n");
	my $before = everything($repo);

	my $got = collect($repo, 'uncommitted');
	for my $name ('first', 'second') {
		my $copy = $got->{$name};
		is_deeply([leading_out($copy, $got->{first}, $copy)], [], "$name copy: no link leaves the copies");
		for my $folder ('packages/cart', '.') {
			my $tool = $folder eq '.' ? 'teller' : 'check';
			# Without its state pnpm installs before it runs anything.
			unlink glob "'$copy/node_modules/.pnpm-workspace-state*' '$copy/node_modules/.modules.yaml'";
			# And it makes the nested link anew.
			unlink "$copy/$deep" or rmdir "$copy/$deep";
			chdir "$copy/$folder" or die $!;
			my $direct = `node_modules/.bin/$tool 2>&1`;
			like($direct, qr/$tool in .*change-review/, "$name copy, $folder: the tool itself runs");
			$said = `pnpm exec $tool 2>&1`;
			chdir $home;
			like($said, qr/$tool in .*change-review/, "$name copy, $folder: pnpm exec runs") or diag $said;
			ok(-e "$copy/node_modules/.modules.yaml", "$name copy, $folder: and it had installed anew") or diag $said;
			ok(-l "$copy/$deep", "$name copy, $folder: the nested link too");
			is(readlink "$repo/$deep", ($before->{"/$deep"} =~ /^link (.*)/s)[0], "$name copy, $folder: that of the project was not turned");
			is_deeply(everything($repo), $before, "$name copy, $folder: the project is byte for byte as it was");
		}
	}
	my ($checked, $code) = run_script($repo, 'record.pl', '', 'check', $got->{material});
	is($checked, "The review left the project as it was.\n", 'and the comparison says so');
};

done_testing();
