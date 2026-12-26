package SpecSync::Project;

# Which project this is, where its history lies, and the folder where the
# plugin keeps its runs. Mostly copied from agent-retro, as plugins cannot
# share files. Everything kept is on this computer, outside the project.

use strict;
use warnings;
use Cwd ();
use Digest::MD5 ();
use Exporter 'import';
use Fcntl qw(O_CREAT O_EXCL O_WRONLY);
use File::Path ();
use File::Spec ();
use Getopt::Long ();
use SpecSync::Json qw(decode);

our @EXPORT_OK = qw(slashes git top roots options session_files store own_run slurp keep create list inside real_path);

sub slashes {
	my ($path) = @_;
	$path =~ s{\\}{/}g;
	return $path;
}

# Output of a git command in a directory, or undef when it failed.
sub git {
	my ($dir, @args) = @_;
	local $ENV{GIT_OPTIONAL_LOCKS} = 0;
	open my $saved, '>&', \*STDERR or return undef;
	open STDERR, '>', File::Spec->devnull or return undef;
	my $pid = open my $pipe, '-|', 'git', '-C', $dir, '-c', 'core.quotepath=off', @args;
	open STDERR, '>&', $saved;
	return undef if !$pid;
	binmode $pipe;
	local $/;
	my $out = <$pipe>;
	close $pipe;
	return $? == 0 ? $out // '' : undef;
}

# A path with links and dots resolved, or as it is when there is nothing.
sub real_path {
	my $path = slashes($_[0]);
	return slashes((length $path && -e $path ? eval { Cwd::realpath($path) } : undef) // $path);
}

# The working tree that a directory belongs to, or the directory itself.
sub top {
	my ($dir) = @_;
	my $top = git($dir, 'rev-parse', '--show-toplevel') // '';
	$top =~ s/\r?\n\z//;
	return length $top ? $top : slashes($dir) =~ s{/+\z}{}r;
}

# The directories of a project: its main working tree first, then the others.
# Outside git the directory itself, which can also have a second name that git
# does not use: a link, or a short name of Windows.
sub roots {
	my ($dir) = @_;
	my @roots = map { /^worktree (.+?)\r?\z/ ? $1 : () } split /\n/, git($dir, 'worktree', 'list', '--porcelain') // '';
	push @roots, slashes($dir) if !grep { inside($dir, $_) } @roots;
	return @roots;
}

# The options of a script, each at most once unless it takes a list: a
# permission rule of the skill fixes the first ones, and a later one must not
# replace them.
sub options {
	my ($usage, @specs) = @_;
	my $parser = Getopt::Long::Parser->new(config => [qw(no_auto_abbrev no_ignore_case)]);
	my (%all, %want);
	my %list = map { /^(\w+)=s@/ ? ($1 => 1) : () } @specs;
	my $fine = $parser->getoptions(map { my ($name) = /^(\w+)/; (s/@\z//r => sub { push @{ $all{$name} }, "$_[1]" }) } @specs);
	for my $name (keys %all) {
		die "--$name is given twice.\n" if !$list{$name} && @{ $all{$name} } > 1;
		$want{$name} = $list{$name} ? $all{$name} : $all{$name}[0];
	}
	$want{$_} //= [] for keys %list;
	die "Usage: $usage" if !$fine || !$want{data} || !$want{project};
	return %want;
}

# Letters outside ASCII keep their case: a path is bytes here.
sub same_case { return $^O =~ /cygwin|msys|MSWin|darwin/ ? lc $_[0] : $_[0] }

sub inside {
	my ($path, $root) = map { same_case(slashes($_)) } @_;
	$root =~ s{/+\z}{};
	return $path eq $root || index($path, "$root/") == 0;
}

# Transcripts of the project's main sessions. Folders are named after the
# directory with other characters replaced, so two directories can share one:
# the directory written in the file decides. The current session counts
# wherever it began. $also are folders that the user named.
#
# Returns { files => [...], left => { separate | gone | above => { DIR => count } } }:
# "left" are sessions that may belong to the project, for the user to decide.
sub session_files {
	my ($session, $roots, $also) = @_;
	my $home = $ENV{CLAUDE_CONFIG_DIR} || ($ENV{HOME} || $ENV{USERPROFILE} || '') . '/.claude';
	my ($name) = same_case($roots->[0]) =~ m{([^/]+)/*\z};
	my (@files, %left);
	for my $file (map { list($_, qr/\.jsonl\z/) } list(slashes($home) . '/projects', qr/^[^.]/)) {
		my $cwd = first_cwd($file);
		if (defined $session && $file =~ m{/\Q$session\E\.jsonl\z}) { push @files, $file; next }
		next if !defined $cwd || ref $cwd;
		$cwd = slashes($cwd);
		# Under a folder above the project other projects lie too.
		if (grep { inside($cwd, $_) && (!above($_, $roots) || inside($_, $cwd)) } @$also) { push @files, $file }
		elsif (my ($root) = grep { inside($cwd, $_) } @$roots) {
			my $separate = repository_below($cwd, $roots);
			if (defined $separate) { $left{separate}{$separate}++ }
			else { push @files, $file }
		}
		elsif (above($cwd, $roots)) { $left{above}{$cwd}++ }
		elsif (defined $name && !-d $cwd && grep { index($_, $name) >= 0 } split m{/}, same_case($cwd)) { $left{gone}{$cwd}++ }
	}
	return { files => \@files, left => \%left };
}

sub above { my ($dir, $roots) = @_; return grep { inside($_, $dir) && !inside($dir, $_) } @$roots }

# The repository of its own that a directory inside the project belongs to: a
# clone or a submodule, not a working tree of the project.
sub repository_below {
	my ($dir, $roots) = @_;
	$dir =~ s{/+\z}{};
	while (length $dir && !grep { inside($_, $dir) } @$roots) {
		return $dir if -e "$dir/.git";
		$dir =~ s{/[^/]*\z}{} or last;
	}
	return undef;
}

sub list {
	my ($dir, $wanted) = @_;
	opendir my $in, $dir or return ();
	return map { "$dir/$_" } sort grep { $_ =~ $wanted } readdir $in;
}

sub first_cwd {
	my ($file) = @_;
	open my $in, '<:raw', $file or return undef;
	while (my $line = <$in>) {
		return eval { decode($1) } if $line =~ /"cwd"\s*:\s*("(?:[^"\\]|\\.)*")/;
	}
	return undef;
}

# Whether this is the data folder that Claude Code gives to this plugin:
# .../plugins/data/spec-sync-MARKETPLACE. The same folder can have two names.
sub own_data {
	my ($data) = @_;
	my ($parent, $name) = slashes($data) =~ m{^(.+)/([^/]+)/?\z} or return 0;
	return 0 if $name !~ /^spec-sync(?:-[\w-]+)?\z/ || -l "$parent/$name";
	my @plugins = map { slashes($_) . '/data' } grep { defined && length } $ENV{CLAUDE_CODE_PLUGIN_CACHE_DIR},
		map({ defined && length() ? "$_/plugins" : () } $ENV{CLAUDE_CONFIG_DIR}),
		map({ defined && length() ? "$_/.claude/plugins" : () } @ENV{qw(HOME USERPROFILE)});
	my @is = stat $parent;
	for my $own (@plugins) {
		return 1 if same_case($own) eq same_case($parent);
		my @own = stat $own;
		return 1 if @is && @own && "@is[0, 1]" eq "@own[0, 1]" && $is[1];
	}
	return 0;
}

# The folder of a project inside the plugin's data folder.
sub store {
	my ($data, $root) = @_;
	die "This is not the data folder of spec-sync: $data\n" if !own_data($data);
	my $path = same_case(slashes($root));
	$path =~ s{/+\z}{};
	my ($name) = $path =~ m{([^/]+)\z};
	($name //= 'project') =~ s/[^A-Za-z0-9]+/-/g;
	return slashes($data) . "/$name-" . substr Digest::MD5::md5_hex($path), 0, 8;
}

# The run that a path belongs to, and the rest of the path. Nothing for a path
# that is no run of this plugin or could lead out of it.
sub own_run {
	my ($path) = @_;
	my ($data, $run, $rest) = slashes($path // '') =~ m{^(.+)/([\w-]+/run-\d{8}-\d{6}-\w{4})(?:/(.*))?\z}s or return;
	$rest //= '';
	return if "$data/$rest" =~ m{(?:^|/)\.\.?(?:/|\z)} || $rest =~ /[\x00-\x1f:]/ || !own_data($data) || !-d "$data/$run";
	return ("$data/$run", $rest =~ s{/+\z}{}r);
}

sub slurp {
	my ($file) = @_;
	open my $in, '<:raw', $file or return undef;
	local $/;
	return <$in> // '';
}

# Replaces the file in one step, so a reader never sees half of it.
sub keep {
	my ($file, $text) = @_;
	(my $dir = $file) =~ s{/[^/]*\z}{};
	File::Path::make_path($dir, { mode => 0700 });
	open my $out, '>:raw', "$file.$$" or die "$file: $!\n";
	print {$out} $text;
	close $out or die "$file: $!\n";
	rename "$file.$$", $file or die "$file: $!\n";
}

# Writes a new file. False when there is one: of several processes one wins.
sub create {
	my ($file, $text) = @_;
	(my $dir = $file) =~ s{/[^/]*\z}{};
	File::Path::make_path($dir, { mode => 0700 });
	sysopen my $out, $file, O_CREAT | O_EXCL | O_WRONLY or return 0;
	binmode $out;
	print {$out} $text;
	return close $out;
}

1;
