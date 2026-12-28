package ChangeReview::TaskRules;

# Decides which shell commands the reviewer of one task may run. It works in
# the project itself, where it reads, runs the tests, and breaks code only with
# mutate.pl. This stops mistakes, not a program bent on doing harm: it reads the
# command, not what a script or a test does. So a script of a package that
# writes, as "npm run format" may, stays open, and so does a tool that the list
# of rewriting tools below does not name. Other examples of what is not seen:
# files that sort -o, tar, unzip or find -fprint write, cargo clean, make
# install, npm login, npm pkg set, installers of other tools such as mvn install
# or dotnet add package, what cmd /c runs, a script given to a shell as a
# here-document or a $(...) in the text of one, a cd that never happens, as in
# "false && cd X; rm y", and variables that make a test update its snapshots.
# Comparisons behind && or in parentheses inside [[ ]], and arithmetic with
# parentheses, quotes or a ${...} in it, may be refused though harmless.

use strict;
use warnings;
use Cwd ();
use File::Basename qw(basename dirname);
use Getopt::Long ();
use ChangeReview::Cage qw(%FORBIDDEN %INSTALLER %WRITER denied installs);
use ChangeReview::Git qw(git lines native slashes);
use ChangeReview::Shell qw(run_through program nested);

my $WINDOWS = $^O =~ /cygwin|msys/;
my $MUTATE = dirname(__FILE__) . '/../mutate.pl';

# Stand for $TMPDIR and ${TMPDIR:-/tmp} in a command: the one variable whose
# value is known here. Without a value the first is empty for the shell, and
# what follows it means another place.
my $TMPDIR = "\1";
my $TMPDIR_OR_TMP = "\2";
my $ADVICE = 'use "${TMPDIR:-/tmp}/NAME"';

my %READS = map { $_ => 1 } qw(status diff log show blame grep ls-files ls-tree cat-file rev-parse rev-list merge-base describe);
my %DELETES = map { $_ => 1 } qw(rm rmdir del rd remove-item unlink shred rimraf);
my %WRITES = (%WRITER, mkdir => 1);
# playwright is a test tool, but installs browsers.
my %MANAGER = (%INSTALLER, map { $_ => 1 } qw(yarnpkg pipenv pdm hatch rye playwright));
my %FETCHES = map { $_ => 1 } qw(pnpx bunx uvx pipx);
my %OUTSIDE = (%FORBIDDEN, 'docker-compose' => 1);

# What changes packages, beside the words that installs() knows.
my %CHANGES = map { $_ => 1 } qw(uninstall un rm unlink up upgrade prune dedupe rebuild unpublish it cit clean-install install-test install-ci-test install-deps download lock);
my $CHANGES = qr{^(?:(?:npm|pnpm|yarn|bun|poetry) version \S|npm audit fix|go mod (?:tidy|vendor|edit|init)|uv (?:tool|venv))};

# Tests, linters and formatters that rewrite files of the project: with an
# option that any of them may have, with one of their own, or unless an option
# makes them only check. These read and may look for such a word.
my $READER = qr/^(?:git|find|xargs|[ef]?grep|rg|echo|printf)\z/;
my $REWRITES = qr/^--(?:fix|fix-only|write|updateSnapshot|update-snapshots?|snapshot-update|test-update-snapshots)(?:=|\z)/;
my $UPDATES = qr/^(?:-u|--?update)(?:=|\z)/;
my %REWRITES_WITH = (
	(map { $_ => $UPDATES } qw(vitest jest ava playwright)),
	(map { $_ => qr/^-w\z/ } qw(prettier gofmt goimports shfmt)),
	(map { $_ => qr/^(?:-i|--in-place)\z/ } qw(clang-format autopep8 yapf)),
	rubocop => qr/^(?:-[aA]|--auto-?correct(?:-all)?)\z/,
);
my $CHECKS = qr/^(?:--check|--check-only|-c|--diff|--verify-no-changes|--version|--help|-h)\z/;
my %REWRITES_UNLESS_CHECK = map { $_ => 1 } 'black', 'isort', 'rustfmt', 'ruff format', 'cargo fmt', 'cargo fix', 'go fmt', 'go fix', 'deno fmt', 'dotnet format';

my $NONE = qr/(?!)/;

# Options whose value is the next word, so that it is not taken for a file, a
# command or the name of a script. An option without a value must not stand
# here: it would hide the command behind it. So -n is here for conda and not for
# uv. Without an entry of its own a manager has that of "manager".
my %VALUED = (
	manager => qr/^(?:-F|--filter|-C|--prefix|--cwd|--project|--directory|--manifest-path)\z/,
	npm => qr/^(?:-w|--workspace|-C|--prefix)\z/,
	'npm exec' => qr/^(?:-c|--call|--package|-w|--workspace|-C|--prefix)\z/,
	pnpm => qr/^(?:-[CF]|--(?:dir|filter|filter-prod|env-file|registry|reporter|loglevel|workspace-concurrency|store-dir|state-dir|test-pattern|resume-from))\z/,
	uv => qr/^(?:-[pifPC]|--(?:python|python-platform|extra|no-extra|group|no-group|only-group|env-file|package|project|directory|config-file|cache-dir|color
		|index|default-index|index-url|extra-index-url|find-links|index-strategy|keyring-provider|allow-insecure-host|link-mode|resolution|prerelease|fork-strategy|exclude-newer
		|upgrade-group|config-setting|config-settings-package|(?:no-editable|upgrade|prerelease|exclude-newer|no-sources|reinstall|refresh|no-build|no-binary|no-build-isolation)-package))\z/x,
	poetry => qr/^(?:-[PC]|--project|--directory)\z/,
	pipenv => qr/^--(?:python|pypi-mirror)\z/,
	pdm => qr/^(?:-[pkc]|--project|--skip|--config|--venv|--env|--env-file|--working-dir)\z/,
	hatch => qr/^(?:-[ep]|--env|--project|--data-dir|--cache-dir|--config)\z/,
	'hatch run' => $NONE,
	rye => qr/^--pyproject\z/,
	conda => qr/^(?:-[np]|--name|--prefix|--cwd)\z/,
	npx => qr/^(?:-p|--package|-c|--call|-w|--workspace)\z/,
	python => qr/^-[WX]\z/,
	xargs => qr/^(?:-[InPLdsaEJRS]|--(?:max-args|max-procs|max-chars|delimiter|arg-file|process-slot-var))\z/,
	sed => qr/^(?:-l|-\w*[ef]|--expression|--file)\z/,
	cp => qr/^-S\z/, mv => qr/^-S\z/,
	touch => qr/^(?:-[dtr]|--date|--reference)\z/,
	truncate => qr/^(?:-[sr]|--size|--reference)\z/,
	install => qr/^-[mogS]\z/,
	mkdir => qr/^-m\z/,
	patch => qr/^-[ipdDBFrVYz]\z/,
);

my ($why, $start, %visited, %projects, @made);

# Returns the hook's JSON: a refusal, or nothing.
sub answer {
	my ($input) = @_;
	my $call = eval { JSON::PP->new->utf8->decode($input) } or return '';
	# Paths are bytes here, and in JSON they are letters.
	my ($command, $cwd) = map { my $text = $_ // ''; utf8::encode($text); $text } $call->{tool_input}{command}, $call->{cwd};
	$start = slashes($cwd);
	%visited = ($start => 1);
	my $scope = { dir => $start, redirect => sub { written($_[1], $_[0]) } };
	judge($command, ($call->{tool_name} // '') eq 'PowerShell', $scope);
	return '' if !defined $why;
	utf8::decode($why);
	return denied($why);
}

sub refuse {
	$why //= $_[0];
	return;
}

# A word as it stood in the command, as far as it is known.
sub shown {
	my ($word) = @_;
	$word =~ s/$TMPDIR/\$TMPDIR/g;
	$word =~ s/$TMPDIR_OR_TMP/\${TMPDIR:-\/tmp}/g;
	$word =~ s/\0/.../g;
	return $word;
}

sub judge {
	my ($text, $powershell, $scope) = @_;
	if ($text !~ /\bTMPDIR\+?=/) {
		$text =~ s/\$(?:TMPDIR\b|\{TMPDIR\})/$TMPDIR/g;
		$text =~ s/\$\{TMPDIR:-\/tmp\/?\}/$TMPDIR_OR_TMP/g;
	}
	run_through($text, $powershell, $scope, \&command);
}

sub command {
	my ($words, $scope) = @_;
	return if defined $why || $words->[0] eq 'command' && ($words->[1] // '') =~ /^-[vV]\z/;
	my ($program, @args) = program(@$words) or return;
	$program =~ s/\.(?:cmd|bat)\z//;
	$program =~ s/^pip[\d.]+\z/pip/;
	# cargo +nightly fmt
	shift @args if $program eq 'cargo' && ($args[0] // '') =~ /^\+/;
	# env -C FOLDER rm x
	my $folder = value_of('-C|--chdir', @$words[0 .. $#$words - @args - 1]);
	if (defined $folder) {
		$scope = {%$scope};
		enter($scope, 'cd', $folder);
	}
	return rewriting($program) if rewrites($program, @args);

	if ($program =~ /^(?:cd|chdir|pushd|popd|set-location|push-location|pop-location|sl)\z/) { enter($scope, $program, @args) }
	elsif (my ($text, $powershell) = nested($program, @args)) { judge($text, $powershell, $program eq 'eval' ? $scope : {%$scope}) }
	elsif ($program eq 'git') { git_command(@args) }
	elsif ($program eq 'find') { find($scope, @args) }
	elsif ($program eq 'xargs') {
		my @rest = after_options($VALUED{xargs}, @args);
		my $placed = grep { /^(?:-I|--replace)/ } @args[0 .. $#args - @rest];
		command([@rest, $placed ? () : "\0"], $scope) if @rest;
	}
	elsif ($program eq 'npx') {
		my @rest = after_options($VALUED{npx}, @args);
		my @options = @args[0 .. $#args - @rest];
		return fetches($program) if !says_no(@options);
		my $text = value_of('-c|--call', @options);
		judge($text, 0, {%$scope}) if defined $text;
		command(\@rest, $scope) if @rest;
	}
	elsif ($program eq 'corepack') { ($args[0] // '') =~ /^(?:npm|pnpm|yarn)\z/ ? command(\@args, $scope) : fetches($program) }
	elsif ($FETCHES{$program}) { fetches($program) }
	elsif ($MANAGER{$program}) { manager($scope, $program, @args) }
	elsif ($program =~ /^(?:python[\d.]*|py)\z/) {
		while (@args && $args[0] =~ /^-/ && $args[0] ne '-m') { shift @args if shift(@args) =~ $VALUED{python} }
		command([@args[1 .. $#args]], $scope) if @args > 1 && $args[0] eq '-m';
	}
	elsif ($program eq 'mutate.pl') {
		# program() has cut off the folder.
		my ($script) = grep { lc basename(slashes($_)) eq $program } @$words;
		mutation($scope, $script // '', @args);
	}
	elsif ($program =~ /^(?:perl|ruby)\z/) { interpreter($scope, $program, @args) }
	elsif ($program eq 'sed') {
		return if !grep { /^-[nErsuzb]*i|^--in-place/ } @args;
		my @files = grep { length } operands($VALUED{sed}, @args);
		shift @files if !grep { /^-\w*[ef]\z|^--(?:expression|file)\b/ } @args;
		written($scope, $_) for @files;
	}
	elsif ($DELETES{$program}) { written($scope, $_, 1) for operands($NONE, @args) }
	elsif ($WRITES{$program}) { writer($scope, $program, @args) }
	elsif ($OUTSIDE{$program}) {
		refuse("$program is not for this review, which uses no network, containers, services or other agents: check by reading and by the tests, and say what stays open.");
	}
}

sub fetches {
	refuse("$_[0] may fetch what it runs: call the installed tool instead, as npx --no NAME, pnpm exec NAME or node_modules/.bin/NAME.");
}

sub rewrites {
	my ($program, @args) = @_;
	return 0 if $program =~ $READER;
	my $own = $REWRITES_WITH{$program};
	return 1 if grep { $_ =~ $REWRITES || $own && $_ =~ $own } @args;
	my ($verb) = operands($NONE, @args);
	return ($REWRITES_UNLESS_CHECK{$program} || $REWRITES_UNLESS_CHECK{ "$program " . ($verb // '') }) && !grep { $_ =~ $CHECKS } @args;
}

sub rewriting {
	refuse("$_[0] would rewrite files of the project here: run it so that it only checks, without --fix, --write or an update of snapshots, or with --check.");
}

sub says_no { return scalar grep { /^--no(?:-install)?\z/ } @_ }

# The arguments that are no options. $valued matches the options with a value.
sub operands {
	my ($valued, @args) = @_;
	my @found;
	while (@args) {
		my $arg = shift @args;
		return (@found, @args) if $arg eq '--';
		if ($arg !~ /^-./) { push @found, $arg }
		elsif ($arg =~ $valued) { shift @args }
	}
	return @found;
}

# The arguments from the first one that is no option.
sub after_options {
	my ($valued, @args) = @_;
	while (@args && $args[0] =~ /^-/) { shift @args if shift(@args) =~ $valued }
	return @args;
}

# The value of the last option that matches.
sub value_of {
	my ($option, @args) = @_;
	my $value;
	for my $i (0 .. $#args) {
		if ($args[$i] =~ /^(?:$option)\z/) { $value = $args[ $i + 1 ] }
		elsif ($args[$i] =~ /^(?:$option)=(.*)/s) { $value = $1 }
	}
	return $value;
}

sub enter {
	my ($scope, $program, @args) = @_;
	my ($to) = grep { !/^-./ } @args;
	$to //= '~' if $program eq 'cd';
	my $path = defined $to && $to ne '-' ? whole($scope, $to) : undef;
	# After "cd nowhere; rm x" the shell is still where it was.
	undef $path if defined $path && !-d $path && !grep { inside($_, real($path)) } @made;
	$scope->{dir} = $path;
	$visited{$path} = 1 if defined $path;
}

sub git_command {
	my @args = after_options(qr/^(?:-C|-c|--git-dir|--work-tree|--namespace|--config-env)\z/, @_);
	my $verb = shift @args // '';
	return refuse('This git command may change something: only ' . join(', ', sort keys %READS) . ' and branch --show-current are for this review, so read with one of them.')
		if !$READS{$verb} && !($verb eq 'branch' && "@args" eq '--show-current');
	refuse('git writes no files in this review: leave --output out and read what it prints.') if grep { /^--ou/ && !/^--output-indicator/ } @args;
}

sub find {
	my ($scope, @args) = @_;
	shift @args while @args && $args[0] =~ /^-[HLP]\z/;
	my @from;
	push @from, shift @args while @args && $args[0] !~ /^[-(!]/;
	@from = ('.') if !@from;
	while (@args) {
		my $arg = shift @args;
		if ($arg eq '-delete') { written($scope, $_, 1) for @from }
		elsif ($arg =~ /^-(?:exec|ok)(?:dir)?\z/) {
			my @words;
			while (@args) {
				my $word = shift @args;
				last if $word eq ';' || $word eq '+' && @words && $words[-1] eq '{}';
				push @words, $word;
			}
			command([map { $_ eq '{}' ? @from : $_ } @words], {%$scope}) if @words;
		}
	}
}

sub manager {
	my ($scope, $program, @args) = @_;
	my @rest = after_options($VALUED{$program} // $VALUED{manager}, @args);
	splice @rest, 0, 2 if $program =~ m{^yarn} && ($rest[0] // '') eq 'workspace';
	# "uv pip install", but not the "add" of "pnpm vitest -t add".
	my ($verb, $next) = @rest;
	$_ //= '' for $verb, $next;
	my @words = grep { !m{^(?:-|\z)} } $verb, $next;
	if ($program eq 'npm' && $verb eq 'exec') {
		my ($end) = grep { $args[$_] eq '--' } 0 .. $#args;
		return fetches('npm exec') if !says_no(defined $end ? @args[0 .. $end] : @args);
	}
	if ($verb eq 'exec' || $verb eq 'run' && $program =~ m{^(?:uv|poetry|pipenv|pdm|hatch|rye|conda)\z}) {
		my @inner = after_options($VALUED{"$program $verb"} // $VALUED{$program} // $NONE, @rest[1 .. $#rest]);
		my @options = @args[0 .. $#args - @inner];
		return fetches("$program run --with") if $program eq 'uv' && grep { m{^(?:-w|--with(?:-requirements|-editable)?)(?:=|\z)} } @options;
		my $text = $program eq 'npm' ? value_of('-c|--call', @options) : undef;
		judge($text, 0, {%$scope}) if defined $text;
		# These give all the words to a shell.
		if ($program eq 'bun' || $program eq 'pnpm' && grep { m{^(?:-c|--shell-mode)\z} } @options) { judge("@inner", 0, {%$scope}) }
		elsif (@inner) { command(\@inner, $scope) }
		return;
	}
	refuse('Install, remove and publish nothing: run what is there, as npm test, pnpm exec NAME or npx --no NAME, and if something is missing, say so.')
		if installs(@words) || $verb !~ m{^(?:run|test)\z} && grep({ $CHANGES{$_} } @words)
		|| "$program @words" =~ $CHANGES
		# Alone it installs.
		|| $program =~ m{^yarn} && !@words && !grep { m{^(?:-v|--version|-h|--help)\z} } @args;
	return if defined $why || !@rest;
	# "npm test -- -u" hands the option on to the test tool.
	my $script = $verb =~ m{^(?:run|run-script|test|t)\z};
	if ($script) { rewriting("$program $verb") if grep { $_ =~ $UPDATES } @rest }
	# "pnpm prettier" is "pnpm exec prettier".
	elsif ($program =~ m{^(?:pnpm|yarn|yarnpkg|bun)\z}) { command(\@rest, $scope) }
}

# perl and ruby: a run of mutate.pl, or files changed in place.
sub interpreter {
	my ($scope, $program, @args) = @_;
	my ($code, $in_place);
	while (@args && $args[0] =~ /^-/) {
		my $option = shift @args;
		last if $option eq '--';
		# The letters before are switches without a value: not the i of -Ilib.
		$in_place = 1 if $option =~ /^-[acnpswlSTUWtuX\d]*i/;
		if ($option =~ /^-[acnpswlSTUWtuX\d]*[eE]\z/) { $code = 1; shift @args }
		elsif ($option eq '-I') { shift @args }
	}
	if ($in_place) {
		shift @args if !$code;
		written($scope, $_) for @args;
	}
	return if $code || $program ne 'perl' || !@args;
	my $script = shift @args;
	if ($script =~ /\0/ && grep { /^--(?:file|recover)\b/ } @args) { refuse('Only the shell knows which script this is: write the path of mutate.pl out.') }
	elsif (lc basename(slashes($script)) eq 'mutate.pl') { mutation($scope, $script, @args) }
}

sub writer {
	my ($scope, $program, @args) = @_;
	my $into = $program =~ /^(?:cp|mv|install)\z/ ? '-\w*t|--target-directory' : $program eq 'patch' ? '-d|--directory' : $program =~ /^(?:copy|move)-item\z/ ? '(?i:-dest\w*)' : undef;
	my $folder = defined $into ? value_of($into, @args) : undef;
	my $valued = $VALUED{$program} // $NONE;
	$valued = qr/$valued|^(?:$into)\z/ if defined $into;
	my @files = operands($valued, @args);

	if ($program =~ /^(?:cp|install|copy-item)\z/) {
		# These only read the others.
		@files = $folder // $files[-1] // ();
	}
	elsif ($program eq 'patch') { @files = grep({ $_ eq '--dry-run' } @args) ? () : ($folder // '.', @files) }
	elsif ($program eq 'dd') { @files = value_of('of', @args) // () }
	elsif ($program =~ /^ch/) {
		# The first one is the mode or the owner, but -w is a mode too.
		shift @files if !grep { /^-[rwxXst]+\z|^--reference/ } @args;
	}
	else { push @files, $folder if defined $folder }
	written($scope, $_) for @files;
	push @made, map { real($_) } grep { defined } map { whole($scope, $_) } @files if $program eq 'mkdir' && !defined $why;
}

# The path that a word means from the folder of the command. Undefined when
# only the shell knows it.
sub whole {
	my ($scope, $word) = @_;
	return undef if $word =~ /\0/;
	$word = slashes($word) if $WINDOWS;
	return undef if $word =~ /^$TMPDIR/ && !length($ENV{TMPDIR} // '');
	$word =~ s{^(?:$TMPDIR|$TMPDIR_OR_TMP)}{slashes($ENV{TMPDIR} || '/tmp')}e;
	$word =~ s{^~(?=/|\z)}{$ENV{HOME} // '~'}e;
	return $word if $word =~ m{^(?:/|[A-Za-z]:)};
	return defined $scope->{dir} ? "$scope->{dir}/$word" : undef;
}

# The one name of a place, through links and the two names that a drive has in
# Git Bash. What does not exist yet hangs on the last folder that does.
sub real {
	my ($path) = @_;
	my $rest = '';
	while (!-e $path && $path =~ m{^(.*?)/+([^/]*)/*\z}s) {
		$rest = "/$2$rest";
		$path = $1 eq '' ? '/' : $1;
	}
	$path = native(Cwd::abs_path($path) // $path) . $rest;
	$path =~ s{//+}{/}g;
	1 while $path =~ s{/\.(?=/|\z)}{};
	1 while $path =~ s{/(?!\.\./)[^/]+/\.\.(?=/|\z)}{};
	$path =~ s{(?<=.)/\z}{};
	# Names that differ only in case may mean the same file.
	utf8::decode($path);
	$path = lc $path;
	utf8::encode($path);
	return $path;
}

sub inside {
	my ($path, $folder) = @_;
	$folder =~ s{/\z}{};
	return $path eq $folder || index($path, "$folder/") == 0;
}

# The project of every folder that the command has been in, with its worktrees.
sub projects {
	return map { @{ $projects{$_} //= [map { real($_) } trees($_)] } } sort keys %visited;
}

sub trees {
	my ($dir) = @_;
	my @trees = (top($dir) // (), map { /^worktree (.+)/ ? $1 : () } lines(git($dir, 'worktree', 'list', '--porcelain')));
	return @trees ? @trees : $dir eq $start ? $dir : ();
}

sub top { return (lines(git($_[0], 'rev-parse', '--show-toplevel')))[0] }

# Refuses a target in the project or in Claude's own folder. What deletes a
# folder must not stand above them either. The data of mutate.pl belong into
# Claude's folder.
sub written {
	my ($scope, $word, $deletes, $data) = @_;
	return if defined $why || $word eq '' || $word eq '-' || $word eq '/dev/null';
	my $shown = shown($word);
	# Of a pattern, and of a name with an unknown part, the folder is known.
	my $path = $word;
	$path =~ s{[^/\\]*[\0*?\[\{].*}{}s if $path !~ m{^(?:[A-Za-z]:)?[/\\]*\0};
	$path = whole($scope, $path)
		// return refuse("Only the shell knows where $shown is: write the path out, or $ADVICE.");
	my @places = real($path);
	# In Git Bash the drives are below it, though Windows has it in a folder.
	my $everything = $deletes && $path =~ m{^/+\z};
	# A link is a file of its own folder too.
	push @places, real($1 eq '' ? '/' : $1) . '/' . lc $2 if $path =~ m{^(.*)/([^/]+)/*\z}s && $2 !~ /^\.\.?\z/;
	my $hits = sub {
		my ($folder) = @_;
		return grep { inside($_, $folder) || $deletes && inside($folder, $_) } @places;
	};
	return refuse("$shown is in the project or holds it, and there this review writes, moves and deletes nothing: $ADVICE, and mutate.pl to break code.")
		if $everything || grep { $hits->($_) } projects();
	my @claude = map { real(slashes($_)) } grep { length } $ENV{CLAUDE_CONFIG_DIR} // '', defined $ENV{HOME} ? "$ENV{HOME}/.claude" : '';
	refuse("$shown belongs to Claude Code: $ADVICE instead.") if !$data && grep { $hits->($_) } @claude;
}

sub mutation {
	my ($scope, $script, @args) = @_;
	my $path = whole($scope, $script);
	return refuse('Only the mutate.pl of change-review may break code in this review: call ' . native(Cwd::abs_path($MUTATE)) . '.')
		if !defined $path || real($path) ne real($MUTATE);
	# As mutate.pl reads them. What it cannot read it refuses itself.
	my %opt;
	local $SIG{__WARN__} = sub { };
	Getopt::Long::Configure('no_auto_abbrev', 'no_ignore_case');
	Getopt::Long::GetOptionsFromArray(\@args, \%opt, 'data=s', 'file=s', 'seconds=i', 'build=s', 'tests-ran', 'recover', 'stop:s', 'hook=s', 'wait=f', 'proof=s') or return;
	written($scope, $opt{data}, 0, 1) if defined $opt{data};
	return if $opt{recover} || !defined $opt{file};
	committed($scope, $opt{file});
	judge($opt{build}, 0, {%$scope}) if defined $opt{build};
	# One word goes through the shell, several are a command.
	if (@args == 1) { judge($args[0], 0, {%$scope}) }
	elsif (@args) { command(\@args, {%$scope}) }
}

# Only a file that git can give back may be broken.
sub committed {
	my ($scope, $file) = @_;
	my $shown = shown($file);
	my $path = whole($scope, $file) // return refuse("Only the shell knows where $shown is: write the path of the file out.");
	return refuse("There is no file $shown here: begin with cd to the folder of the task, and name a committed file.") if !-f $path;
	$path = Cwd::abs_path($path);
	my ($folder, $name) = (dirname($path), basename($path));
	my ($own, $here) = map { defined ? top($_) : undef } $folder, $scope->{dir};
	return refuse("$shown is not in the project where the command runs: begin with cd to the folder of the task.")
		if defined $own && real($own) ne real($here // '/');
	my ($listed) = lines(git($folder, '--literal-pathspecs', 'ls-files', '-v', '--', $name));
	return refuse("git does not track $shown, so nothing could give it back: break a committed file.") if !defined $listed;
	# Another letter than H: git was told not to look for changes.
	refuse("$shown differs from the last commit, and that work could be lost: break another file, or say in the report why nothing was broken.")
		if $listed !~ /^H / || (git($folder, '--literal-pathspecs', 'status', '--porcelain', '--', $name) // '?') ne '';
}

1;
