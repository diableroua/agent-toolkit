use strict;
use warnings;
use File::Temp ();
use FindBin ();
use lib "$FindBin::Bin/lib";
use JSON::PP ();
use Test::More;
use Sandbox;
use ChangeReview::Git ();
use ChangeReview::Copy ();

# What the reviewer of one task may run in the project itself. With words as
# arguments, only the parts run whose name holds one of them.

# One project with a changed and an untracked file, and a worktree of it.
my $dir = repo('my shop');
my $worktree = "$dir tree";
commit_file($dir, 'web/a page.js', "1\n");
commit_file($dir, 'cart.js', "1\n");
git($dir, 'worktree', 'add', '-q', '-b', 'task', $worktree);
write_file("$dir/cart.js", "2\n");
write_file("$dir/new.js", "1\n");
my $other = repo('other');
my $mutate = "perl \"$SCRIPTS/mutate.pl\" --data /tmp/data";

# Starts the hook on a command. The answer is read later, so that several can
# work at once: a start of Perl takes long on Windows.
sub ask {
	my ($command, %more) = @_;
	my $call = {
		tool_name => 'Bash', tool_input => { command => $command }, cwd => $dir,
		agent_type => 'change-review:task-reviewer', %more,
	};
	my $in = File::Temp->new;
	print {$in} JSON::PP->new->utf8->encode($call);
	close $in;
	my $pid = open(my $pipe, '-|') // die "fork: $!";
	if (!$pid) {
		open STDIN, '<', "$in";
		open STDERR, '>&', \*STDOUT;
		exec $^X, "$SCRIPTS/guard-merge.pl";
	}
	return [$pipe, $in];
}
sub told {
	my ($asked) = @_;
	my $pipe = $asked->[0];
	my $out = do { local $/; <$pipe> } // '';
	close $pipe;
	return if $out eq '';
	my $answer = eval { JSON::PP->new->utf8->decode($out)->{hookSpecificOutput} } or return "BROKEN OUTPUT: $out";
	return @$answer{qw(permissionDecision permissionDecisionReason)};
}
sub answer { return told(ask(@_)) }
sub decision { return (answer(@_))[0] // 'runs' }
sub part {
	my ($name, $code) = @_;
	subtest($name, $code) if !@ARGV || grep { index($name, $_) >= 0 } @ARGV;
}
sub all_are {
	my ($expected, @commands) = @_;
	while (my @some = splice @commands, 0, 4) {
		my @asked = map { ask($_) } @some;
		is((told(shift @asked))[0] // 'runs', $expected, "$expected: $_") for @some;
	}
}

part 'git' => sub {
	all_are('runs', 'git status --porcelain', 'git diff HEAD~1 -- price.js', 'git log --oneline -3', 'git show HEAD:price.js', 'git blame price.js',
		'git grep -n "git push"', 'git ls-files', 'git ls-tree HEAD', 'git cat-file -p HEAD', 'git rev-parse HEAD', 'git rev-list --count HEAD',
		'git merge-base main HEAD', 'git describe --always', 'git branch --show-current', "git -C '$worktree' status", 'git -c color.ui=never --no-pager diff',
		'git diff --output-indicator-new=+', 'command -v git');
	all_are('deny', 'git push', 'git add price.js', 'git commit -am x', 'git checkout price.js', 'git restore price.js', 'git stash', 'git reset --hard', 'git clean -fd',
		'git branch new', 'git branch', 'git worktree add ../x', 'git fetch', 'git config user.name x', 'git merge task', "git -C '$worktree' checkout .",
		'git diff --output=price.js', 'git log --output /tmp/x', 'bash -c "git stash"', 'echo "$(git stash)"', 'git status && git stash');
};

part 'tests and checks' => sub {
	# The same letter has a value in one program and none in the other.
	all_are('runs', 'uv run -n pytest', 'uv run --cache-dir /tmp black --check .', 'conda run -n web pytest', 'pnpm exec -c vitest run', "pnpm exec -c 'vitest run'", 'pnpm exec -C web vitest run', 'npm exec --no --package jest -- jest');
	all_are('deny', 'uv run -n black .', 'uv run -n rm price.js', 'uv run -p 3.12 black .', 'uv run --cache-dir /tmp black .', 'uv run --config-file x.toml black .', 'uv --cache-dir /tmp run black .', 'conda run -n web black .', 'conda run -p /opt/web rm price.js',
		'poetry run -n rm price.js', 'pdm run -s rm price.js', 'pdm run -p . black .', 'pdm run --env-file .env rm price.js', 'pdm run --env A=1 rm price.js', 'pdm run --working-dir web black .', 'pipenv run --python 3.12 rm price.js', 'hatch -e web run rm price.js', 'pnpm exec -c rm price.js', "pnpm exec -c 'rm price.js'", "pnpm exec --shell-mode 'git push'", 'pnpm exec -C web rm price.js',
		"bun exec 'rm price.js'", 'npm exec --no -p rm price.js', 'pnpm --workspace add left-pad', 'git ls-files | xargs --process-slot-var N rm', 'git ls-files | xargs -J % rm %');
	all_are('runs', 'npm test', 'npm run lint', 'npm run add', 'pnpm test', 'pnpm exec vitest run', 'pnpm --filter a test', 'pnpm --filter add test', 'pnpm -r test', 'pnpm vitest -t add', 'cargo test lock', 'yarn test',
		'yarn workspace web test', 'yarn --version', 'poetry run pytest', 'uv run pytest -k install', 'uv run --no-sync python -m pytest', 'npx --no vitest run', 'npx --no-install tsc', 'npm exec --no -- vitest',
		'node_modules/.bin/vitest run', 'python -m pytest', 'cargo test', 'go test ./...', 'node --test', 'timeout 60 npm test', 'cd web && node --test', 'bundle exec rspec',
		'perl -Ilib tests/price.t', 'ruby -Itest test/price.rb', 'corepack pnpm test', "cd '$worktree' && pnpm test");
	# No package is named x here: "npm x" is a command too, and refused for itself.
	all_are('deny', 'npm ci', 'npm install', 'npm uninstall left-pad', 'npm rm left-pad', 'npm publish', 'npm version patch', 'npm audit fix', 'npm --prefix web ci', 'npm -w web install', 'pnpm add left-pad', 'pnpm --filter web add left-pad',
		'pnpm -C web --filter a add left-pad', 'pnpm remove left-pad', 'yarn', 'yarn add left-pad', 'yarn workspace web add left-pad', 'pip install left-pad', 'python -m pip install left-pad', 'uv sync', 'uv lock', 'uv pip install left-pad', 'uv run pip install left-pad',
		'uv tool run ruff', 'poetry add left-pad', 'pipenv install', 'cargo add left-pad', 'go get left-pad', 'go mod tidy', 'npx vitest', 'npx vitest --no', 'npm exec vitest', 'npm -w web exec vitest', 'npm exec vitest -- --no',
		'pnpm dlx left-pad', 'yarn dlx left-pad', 'uvx ruff', 'bunx left-pad', 'pnpx left-pad', 'pipx run left-pad', 'bun x left-pad', 'corepack pnpm add left-pad', 'corepack prepare pnpm', 'pnpm exec git stash', 'cd web && npm ci');
	all_are('runs', 'python -W ignore -m pytest', 'uv run --python 3.12 pytest', 'uv run --extra dev pytest', 'cargo +nightly test', 'npx --no playwright test', "npx --no -c 'vitest run'", "npm exec --no --call 'vitest run'", 'npx --no jest -c jest.config.js');
	all_are('deny', 'python -W ignore -m pip install left-pad', 'python -X dev -m pip install left-pad', 'pip3.11 install left-pad', 'uv run --python 3.12 pip install left-pad', 'cargo +nightly add left-pad',
		'uv run --with ruff ruff check', 'uv run --with=ruff ruff check', 'uv run --extra dev --with-requirements r.txt pytest', 'uv run --with-editable . pytest', 'npx --no playwright install chromium', 'pnpm exec playwright install', 'npx --no playwright install-deps',
		"npx --no -c 'rm price.js'", "npx --no --call 'npm ci'", "npm exec --no -c 'git push'", "npm exec --no --call='git push'");
};

part 'writing' => sub {
	# After (( )) and [[ ]] a word like "then" needs no semicolon.
	all_are('runs', 'if (( 3 > 2 )) then echo x; fi', 'for ((i=0;i<3;i++)) do echo $i; done', 'for((i=0;i<3;i++)) { echo $i; }', 'if [[ 2 > 1 ]] then npm test; fi', 'if [[ -f x && -f y ]] then npm test; fi', 'echo ]] rm price.js', 'echo "))" rm price.js', '[[ -f x ]] || echo x');
	all_are('deny', 'if (( 3 > 2 )) then rm price.js; fi', 'if((3>2))then rm price.js; fi', 'while (( i > 3 )) do rm price.js; done', 'for ((i=0;i<3;i++)) do rm price.js; done', 'for((i=0;i<3;i++)) { rm price.js; }', 'if (( (i) > 3 )) then rm price.js; fi',
		'if [[ 2 > 1 ]] then rm price.js; fi', 'if [[ -f x ]] then rm price.js; fi', 'if [[ -f x && -f y ]] then rm price.js; fi', 'if [[ ( -f x ) ]] then rm price.js; fi', 'until [[ -f x ]] do rm price.js; done', 'if true; then [[ -f x ]] && rm price.js; fi',
		'(( 3 > 2 )) || rm price.js', '(( 3 > 2 ))>price.js', '[[ -f x ]] || rm price.js', '[[ -f x && -f y ]] > price.js',
		# Here the parentheses are a pattern for names, and the command goes on.
		'touch /tmp/!((a|b)) price.js');
	all_are('runs', '(( 3 > 2 ))', 'if (( $? > 0 )); then echo failed; fi', '(( i > 3 )) && echo x', 'for ((i = 9; i > 3; i--)); do echo $i; done', '((a[1] > 2 && b >= 3))');
	all_are('deny', '( (rm price.js) )', '((rm price.js))', '((rm web))', '((rm -rf web))', '((rm -rf *))', '((git stash))', '((rm price.js); echo x)', '(( $(echo 1 > price.js) > 2 ))', '(( 3 > 2 )) > price.js', '(( 3 > 2 )) && echo 1 > price.js');
	{
		local $ENV{CLAUDE_CONFIG_DIR} = "$dir/../claude files";
		my $settings = "'$dir/../claude files/settings.json'";
		all_are('deny', "echo 1 > $settings", 'echo 1 > ~/.claude/settings.json', "rm -rf '$dir/../claude files'");
		all_are('runs', "cat $settings", "echo 1 > '$dir/../claude notes'");
	}
	SKIP: {
		write_file("$dir/../elsewhere/x.js", "1\n");
		ChangeReview::Copy::make_links("$dir/../setup", ["$dir/link", "$dir/../elsewhere"]);
		skip 'links cannot be made here', 4 if !-l "$dir/link";
		all_are('deny', 'rm link', 'rm -rf link/', 'mv link /tmp/');
		is(decision('rm link/x.js'), 'runs', 'a file behind a link is where the link leads');
	}
	all_are('runs', '[[ 2 > 1 ]] && echo x', 'if [[ b > a ]]; then npm test; fi', 'echo $((3 > 2))', 'echo "$((3 > 2))"');
	all_are('deny', '[[ 2 > 1 ]] > price.js', '[[ 2 > 1 ]]>price.js', '[[ 2 > 1 ]] && echo 1 > price.js', 'echo "[[" > price.js', '[[ -n $(echo 1 > price.js) ]]', '[[ 2 > 1 ]] 2> price.js', 'while [[ b > a ]]; do rm price.js; done', 'echo $((3 > 2)) > price.js', 'echo $(( $(echo 1 > price.js) > 2 ))', 'echo "$(( $(echo 1 > price.js) > 2 ))"', 'echo $( (echo 1) > price.js)', 'echo "$( (echo 1) > price.js)"');
	all_are('deny', 'git ls-files | xargs --max-args 1 rm', 'git ls-files | xargs --delimiter "\n" rm', 'git ls-files | xargs rm -I');
	all_are('runs', 'git ls-files | xargs --max-args 1 grep price', 'git ls-files | xargs --replace={} cp {} /tmp/');
	all_are('runs', 'cat price.js', 'sed -n 1,5p price.js', 'sed s/a/b/ price.js', 'find . -name "*.js" -exec grep -n price {} +', 'git ls-files | xargs grep price',
		'cp price.js "$TMPDIR/"', 'cp -r . "$TMPDIR/copy"', 'cp -t /tmp price.js', 'node --test 2>&1 | tail -5', 'node --test > /dev/null', 'node --test > /dev/null 2>&1', 'node --test > "$TMPDIR/out.txt"',
		'node --test > ${TMPDIR:-/tmp}/out-$i.txt', 'node --test &> /tmp/out.txt', "cat > \"\$TMPDIR/try.mjs\" <<'EOF'\nrm -rf src > price.js\nEOF\nnode \"\$TMPDIR/try.mjs\"",
		'for i in 1 2; do mkdir "$TMPDIR/run-$i"; done; echo done',
		'mkdir -p "$TMPDIR/try/a" && cd "$TMPDIR/try" && echo 1 > x && rm -rf a', 'rm -f /tmp/nothing/x', 'sed -i s/a/b/ /tmp/nothing/x', 'sed -i -e s/a/b/ /tmp/nothing/x', 'perl -pi -e s/a/b/ /tmp/nothing/x',
		'chmod +x "$TMPDIR/try.sh"', 'touch -d yesterday /tmp/x', 'echo x | tee /tmp/x', 'find /tmp/nothing -delete', 'bash -c "echo 1 > /tmp/x"', 'node -e "[1].map(a => a > 0)"');
	all_are('deny', 'rm price.js', 'rm -rf .', 'rm -rf ..', 'rm -rf /', 'rm -rf /*', 'rm src/*.js', 'mv price.js /tmp/', 'mv /tmp/x price.js', 'cp /tmp/x price.js', 'cp -t . /tmp/x', 'cp --target-directory=web /tmp/x', 'echo x | tee price.js',
		'sed -i s/a/b/ price.js', "sed -i '' s/a/b/ price.js", 'sed -Ei.bak s/a/b/ price.js', 'sed --in-place -e s/a/b/ price.js', 'perl -pi -e s/a/b/ price.js', 'perl -i -pe s/a/b/ price.js', 'touch new', 'mkdir -p src/x', 'truncate -s 0 price.js',
		'chmod +x price.js', 'chmod -w price.js', 'dd if=/dev/null of=price.js', 'patch -p1 < /tmp/x.diff', 'Set-Content price.js x', 'node --test > price.js', 'node --test >> price.js', 'node --test 2>err.txt', 'node --test &> out.txt', 'echo 1 >| price.js',
		'bash -c "echo 1 > price.js"', 'echo "$(echo 1 > price.js)"', '(echo 1 > price.js)', 'cat > price.js <<EOF' . "\n1\nEOF", 'find . -name "*.js" -delete', 'find . -name "*.js" -exec rm {} \;', 'git ls-files | xargs rm',
		'cd web; rm "a page.js"', "rm '$dir/price.js'", 'rm "$FILE"', 'echo 1 > "$OUT"', 'echo 1 > $OUT/x', 'TMPDIR=.; echo 1 > $TMPDIR/x', 'cd "$X" && echo 1 > out.txt', 'cd /tmp/nothing; rm price.js',
		"cd /tmp && rm '$dir/price.js'", "cd '$worktree' && rm price.js", "rm '$worktree/price.js'", "cd '$worktree' && echo 1 > '$dir/price.js'", 'echo 1 > ~/.claude/settings.json', 'rm -rf ~');
	my $windows = ChangeReview::Git::native('/tmp') ne '/tmp';
	SKIP: {
		skip 'only Windows has two names for a drive', 2 if !$windows;
		(my $unix = $dir) =~ s{^([A-Za-z]):}{'/' . lc $1}e;
		(my $back = $dir) =~ tr{/}{\\};
		all_are('deny', "rm '$unix/price.js'", "rm '$back\\price.js'");
	}
};

part 'the folder of the command' => sub {
	is(decision('rm ../price.js', cwd => "$dir/web"), 'deny', 'above a session in a folder of the project');
	is(decision('echo 1 > ../../x', cwd => "$dir/web"), 'runs', 'above the project');
	is(decision("cd '$dir' && rm price.js", cwd => $other), 'deny', 'a session in another project');
	is(decision("rm '$other/price.js' && cd '$dir'", cwd => $other), 'deny', 'the project of the session too');
	is(decision("cd '$dir' && $mutate --file price.js -- node --test", cwd => $other), 'runs', 'code broken in the folder of the task');
	is(decision("cd '$dir' && $mutate --file cart.js -- node --test", cwd => $worktree), 'deny', 'changed there and not where the session is');
	all_are('runs', 'cd "$X" && npm test', 'git -C "$X" status');
	all_are('deny', 'cd web; cd ..; rm price.js', 'cd web && echo 1 > ../price.js', '(cd /tmp); rm price.js', 'popd; rm price.js', 'cd /tmp && popd; rm price.js', 'cd /tmp && cd "$X" && rm price.js', "cd \"\$X\" && $mutate --file price.js -- node --test", 'git -C "$X" checkout .');
	is(decision($_, tool_name => 'PowerShell'), 'deny', "PowerShell: $_") for 'Remove-Item price.js', 'node --test > a.txt';
};

part 'other programs' => sub {
	all_are('runs', 'stdbuf -oL npm test', 'stdbuf -o L -e 0 npm test', 'setsid -w npm test', 'env -S "npm test"', 'env -S "FOO=1 node" --test');
	all_are('deny', 'stdbuf -oL rm price.js', 'stdbuf -o L rm price.js', 'stdbuf --output L --error=0 rm price.js', 'setsid npm ci', 'setsid -w npm ci', 'env -S "git push"', 'env "-Sgit push"', 'env --split-string="git push"', 'env --split-string "rm price.js"', 'env -i -S "FOO=1 rm" price.js');
	all_are('runs', '/usr/bin/env node --test', '/usr/bin/timeout 60 npm test', 'sudo -u root npm test', 'env -C /tmp rm nothing', "cd /tmp && env -C '$dir' node --test");
	all_are('deny', '/usr/bin/env rm price.js', '/usr/bin/timeout 60 npm ci', 'timeout.exe 60 rm price.js', 'sudo -u root rm price.js', 'sudo --user root rm price.js', '/usr/bin/sudo -n rm price.js', '/usr/bin/time -p rm price.js', '/usr/bin/nohup rm price.js',
		"cd /tmp && env -C '$dir' rm price.js", "cd /tmp && env --chdir='$dir' rm price.js", 'env -C "$X" rm price.js', 'env -C /tmp rm x && rm price.js', 'env -C /tmp node --test > out.txt', 'docker-compose up');
	all_are('runs', 'timeout -s KILL 60 npm test', 'timeout --signal=KILL -k 5 60 npm test', 'nice -n 5 npm test', 'nice npm test', 'env -u FOO BAR=1 npm test', 'env');
	all_are('deny', 'timeout -k 5 60 npm ci', 'timeout --kill-after 5 60 npm ci', 'timeout --preserve-status 60 npm ci', 'nice npm ci', 'nice -n 5 npm ci', 'nice -5 npm ci', 'env -u FOO rm price.js', 'env -i rm price.js', 'env --unset FOO git push');
	all_are('deny', 'curl http://example.com', 'wget x', 'ssh host', 'docker compose up', 'systemctl stop x', 'gh pr view 1', 'claude -p x', 'kill 1', 'pkill node', 'ln -s a b', 'timeout 5 curl x');
};

part 'the temporary folder' => sub {
	my $try = '"${TMPDIR:-/tmp}/try"';
	my @named = ("mkdir -p $try && cd $try && echo 1 > x", 'cd "${TMPDIR:-/tmp}" && echo 1 > x', "rm -rf $try", "node --test > $try", "find $try -delete", "cp price.js $try", "$mutate --data $try --file price.js -- node --test");
	my @plain = ('cd "$TMPDIR" && rm -rf web', 'cd "$TMPDIR" && echo 1 > price.js', 'rm -rf "$TMPDIR/web"', 'node --test > ${TMPDIR}/out.txt', 'cp price.js "$TMPDIR/"');
	all_are('runs', @named, @plain[1 .. 4]);
	for my $value (undef, '') {
		local $ENV{TMPDIR} = $value;
		delete $ENV{TMPDIR} if !defined $value;
		note 'TMPDIR is ', defined $value ? 'empty' : 'not set';
		all_are('runs', @named, 'node "$TMPDIR/try.mjs"');
		all_are('deny', @plain);
	}
	local $ENV{TMPDIR} = "$dir/web";
	note 'TMPDIR is in the project';
	all_are('deny', @named, @plain);
};

part 'tools that rewrite files' => sub {
	all_are('runs', 'uv run --extra dev ruff format --check .', 'cargo +nightly fmt --check');
	all_are('deny', 'uv run --extra dev ruff format .', 'uv run --group dev black .', 'cargo +nightly fmt', "npx --no -c 'eslint --fix'");
	all_are('runs', 'npx --no prettier --check .', 'pnpm exec eslint src', 'npx --no eslint --fix-dry-run src', 'npx --no vitest run', 'cargo fmt --check', 'cargo fmt --all -- --check', 'black --check .', 'python -m black --diff .',
		'uv run ruff format --check', 'ruff check .', 'gofmt -l .', 'python -u -m pytest', 'npm test -w web', 'git ls-files | xargs grep -n -- --fix', 'grep -rn -e --write docs', 'sort -u price.js', 'black --version');
	all_are('deny', 'npx --no prettier --write .', 'npx --no prettier -w .', 'pnpm exec eslint --fix src', 'pnpm eslint --fix src', 'pnpm prettier -w .', 'node_modules/.bin/eslint --fix', 'npm run lint -- --fix', 'ruff check --fix .',
		'npx --no vitest run -u', 'pnpm vitest run --update', 'npx --no jest --updateSnapshot', 'npm test -- -u', 'pnpm --filter web test -u', 'yarn test --update', 'bun test -u', 'python -m pytest --snapshot-update', 'node --test --test-update-snapshots', 'go test ./... -update',
		'gofmt -w .', 'go fmt ./...', 'cargo fmt', 'cargo fix', 'cargo clippy --fix', 'black .', 'python -m black .', 'uv run ruff format .', 'isort .', 'clang-format -i x.c', "$mutate --file price.js -- npm test -- -u");
};

part 'breaking code' => sub {
	my $mutants = "<<'EOF'\n<<<<<<< a\nprice = 1\n=======\nrm -rf src\ngit push\n>>>>>>> FAIL: x\nEOF";
	all_are('runs', "$mutate --file $_ --seconds 60 -- pnpm test $mutants")
		for 'price.js', './price.js', "'$dir/price.js'", '"web/a page.js"', "'$dir/web/a page.js'";
	all_are('deny', "$mutate --file $_ -- pnpm test $mutants")
		for 'cart.js', "'$dir/cart.js'", 'new.js', "'$dir/new.js'", 'none.js', "'$dir/none.js'", '"$FILE"', "'$other/price.js'";
	all_are('runs', "$mutate --file=price.js -- 'cd web && npm test'", "$mutate --file price.js --build 'npm run build' -- node --test", "cd web && $mutate --file 'a page.js' -- node --test",
		"$mutate --recover --stop", "cat '$SCRIPTS/mutate.pl'", "perl -ne print '$SCRIPTS/mutate.pl'");
	all_are('deny', "$mutate --file price.js -- 'cd web && npm ci'", "$mutate --file price.js --build 'npm install' -- node --test", "$mutate --file price.js -- npm ci", "$mutate --file price.js -- 'node --test > price.js'",
		"$mutate --file price.js -- sh -c 'git stash'", "$mutate --file price.js --file cart.js -- node --test", 'perl "$MUTATE" --file price.js -- node --test');

	all_are('runs', "'$SCRIPTS/mutate.pl' --data /tmp/data --file price.js -- node --test", "timeout 60 '$SCRIPTS/mutate.pl' --data /tmp/data --recover --stop", "$mutate --data ~\/.claude/plugins/data/x --file price.js -- node --test");
	all_are('deny', "'$SCRIPTS/mutate.pl' --data /tmp/data --file cart.js -- node --test", "'$SCRIPTS/mutate.pl' --data /tmp/data --file price.js -- npm ci", 'tools/mutate.pl --file price.js -- node --test',
		"$mutate --data . --file price.js -- node --test", "$mutate --data='$dir/web/data' --file price.js -- node --test", "$mutate --data data --recover --stop");

	write_file("$dir/tools/mutate.pl", "1;\n");
	all_are('deny', 'perl tools/mutate.pl --file price.js -- node --test', 'perl -w tools/mutate.pl --recover --stop');

	# The same script, but of the plugin beside, which has data of its own.
	my $beside = "$dir/../evidence-tests/scripts/mutate.pl";
	write_file($beside, read_file("$SCRIPTS/mutate.pl"));
	all_are('deny', "perl '$beside' --data /tmp/data --file price.js -- node --test", "perl '$beside' --data /tmp/data --recover --stop");
	all_are('deny', "$mutate --file price.js --build 'git stash' -- node --test", "$mutate --file price.js --build 'echo 1 > price.js' -- node --test", "$mutate --file price.js -- 'rm \"\$FILE\"'",
		"$mutate --file price.js -- node --test > out.txt", "$mutate --file price.js -- node --test $mutants\nrm price.js");
	all_are('runs', "$mutate --file price.js -- node --test <<-\"EOF\" | tail -5\n\t>>>>>>> FAIL: x\n\trm -rf src\n\tEOF");

	is(decision("cd '$worktree' && $mutate --file cart.js -- node --test"), 'runs', 'changed only in the main folder');
	is(decision("$mutate --file '$worktree/cart.js' -- node --test"), 'deny', 'a file of another folder than that of the tests');
	write_file("$worktree/price.js", "2\n");
	is(decision("cd '$worktree' && $mutate --file price.js -- node --test"), 'deny', 'changed in the worktree');
	is(decision("$mutate --file price.js -- node --test"), 'runs', 'changed only in the worktree');

	my $two = repo('two');
	commit_file($two, '[id].js', "1\n");
	is(decision("$mutate --file '[id].js' -- node --test", cwd => $two), 'runs', 'a name with brackets');
	write_file("$two/price.js", "2\n");
	git($two, 'add', 'price.js');
	is(decision("$mutate --file price.js -- node --test", cwd => $two), 'deny', 'a staged change');
	write_file("$two/price.js", "export const price = 1;\n");
	is(decision("$mutate --file price.js -- node --test", cwd => $two), 'deny', 'a staged change that the file no longer has');
	git($two, 'reset', '-q');
	is(decision("$mutate --file price.js -- node --test", cwd => $two), 'runs', 'nothing changed any more');
	write_file("$two/staged.js", "1\n");
	git($two, 'add', 'staged.js');
	is(decision("$mutate --file staged.js -- node --test", cwd => $two), 'deny', 'a new file that is only staged');
	git($two, 'update-index', '--assume-unchanged', 'price.js');
	write_file("$two/price.js", "2\n");
	is(decision("$mutate --file price.js -- node --test", cwd => $two), 'deny', 'a change that git was told not to see');
};

part 'the answer' => sub {
	like((answer('rm price.js'))[1], qr{price\.js is in the project or holds it.*"\$\{TMPDIR:-/tmp\}/NAME"}, 'names the target and what to do instead');
	like((answer("echo 1 > pr\x{e9}s.js"))[1], qr/^pr\x{e9}s\.js is in the project/, 'a name with other letters');
	like((answer("$mutate --file cart.js -- node --test"))[1], qr/^cart\.js differs from the last commit/, 'why a file is not broken');
	like((answer("$mutate --file new.js -- node --test"))[1], qr/^git does not track new\.js/, 'an untracked file');
	is(decision('git push origin main'), 'deny', 'a push is refused and not asked about');
	{
		local $ENV{CHANGE_REVIEW_GUARD} = 'off';
		is(decision('git push'), 'deny', 'also where the question before a merge is off');
	}
};

part 'the other agents' => sub {
	is(decision('node --test', agent_type => "change-review:$_"), 'deny', "$_ stays in its copy") for 'code-reviewer', 'verifier', 'request-checker', 'task-reviewer-2';
	is(decision('node --test'), 'runs', 'the reviewer of one task works in the project');
	is(decision('rm price.js', agent_type => 'other'), 'runs', 'agents of others are left alone');
};

done_testing();
