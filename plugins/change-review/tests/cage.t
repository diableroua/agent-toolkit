use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use JSON::PP ();
use Test::More;
use Sandbox;

# What the hook answers to a command of one of the plugin's agents.
sub decision {
	my ($command, %more) = @_;
	my $call = {
		tool_name => 'Bash', tool_input => { command => $command }, cwd => 'C:/work/shop',
		agent_type => 'change-review:code-reviewer', %more,
	};
	my ($out) = run_script('.', 'guard-merge.pl', JSON::PP->new->utf8->encode($call));
	return $out eq '' ? 'runs' : JSON::PP->new->utf8->decode($out)->{hookSpecificOutput}{permissionDecision};
}

my $cd = 'cd "C:/Temp/change-review/copy-abcd1234" &&';

is(decision("$cd $_"), 'runs', $_) for
	'node --test', 'timeout 60 npm test', 'npx --no vitest run', 'npm run add', 'node_modules/.bin/vitest run', '../../node_modules/.bin/tsc --noEmit', 'pnpm --version',
	'uv run --no-sync pytest', 'npm exec --no -- vitest', 'bun test', 'python -m pytest -k install',
	"node -e \"import('./src/price.js').then(console.log)\"", 'grep -rn "git push" docs',
	"cat > try.mjs <<'EOF'\ngit push\nEOF\nnode try.mjs";

is(decision("$cd $_"), 'runs', $_) for
	'cp ../copy-abcd1234/src/a.js src/a.js', 'sed -i s/a/b/ src/vendors.js', 'sed -n 1,5p node_modules/x/index.js', 'cat vendor/x.go > look.txt';

is(decision("$cd $_"), 'deny', $_) for
	'sed -i s/a/b/ node_modules/x/index.js', 'cp a.js "node_modules/x/a.js"', 'perl -pi -e 1 .venv/lib/x.py', 'echo 1 > vendor/x.go',
	'cd node_modules/x && node -e 1', 'tee node_modules/x/a.js';
is(decision("$cd $_"), 'deny', "$_ may install first") for
	'pnpm exec vitest run', 'timeout 60 pnpm test', 'pnpm -r test', 'pnpm vitest', 'corepack pnpm test', 'yarn test', 'yarn', 'bunx vitest', 'poetry run pytest',
	'uv run pytest', 'uvx ruff', 'pipenv run pytest', 'npm exec vitest', 'CI=1 pnpm exec vitest', 'bash -c "pnpm exec vitest"';
is(decision('cd "C:/Temp/change-review/copy-abcd1234/node_modules/x" && ls'), 'deny', 'starting in a dependency');

is(decision("$cd $_"), 'deny', $_) for
	'git log', 'timeout 5 git show HEAD', 'bash -c "git log"', 'curl http://example.com', 'npm ci', 'pnpm --filter web add x',
	'npx vitest', 'pip install x', 'rm -rf node_modules', 'docker compose up', 'cat C:/work/shop/.env', 'ls /c/work/shop',
	'cat "C:\work\shop\.env"', 'cat ~/.claude/settings.json', 'cat ../request-abcd1234/request.md';

is(decision($_), 'deny', $_) for 'node --test', 'cd C:/work/shop && node --test', 'cd C:/Temp/change-review/copy-abcd1234; git log';
is(decision('cd C:/Temp/change-review/copy-abcd1234 && ls ../shop'), 'runs', 'a folder that only shares a name');
is(decision("$cd git log", agent_type => 'change-review:verifier'), 'deny', 'the verifier too');
is(decision('git log', agent_type => 'other'), 'runs', 'other agents are left alone');

done_testing();
