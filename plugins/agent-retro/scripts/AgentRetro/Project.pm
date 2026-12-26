package AgentRetro::Project;

# Which project this is, where its history lies, and what the plugin keeps
# about it. Everything kept is on this computer, outside the project.

use strict;
use warnings;
use Digest::MD5 ();
use Fcntl qw(O_CREAT O_EXCL O_WRONLY);
use Exporter 'import';
use File::Find ();
use File::Path ();
use Getopt::Long ();
use File::Spec ();
use AgentRetro::Json qw(decode encode);

our @EXPORT_OK = qw(git slashes roots tips options session_files store load keep create retros);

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

# The directories of a project: its main working tree first, then the others.
# Outside git the directory itself, which can also have a second name that git
# does not use: a link, or a short name of Windows.
sub roots {
	my ($dir) = @_;
	my @roots = map { /^worktree (.+?)\r?\z/ ? $1 : () } split /\n/, git($dir, 'worktree', 'list', '--porcelain') // '';
	push @roots, slashes($dir) if !grep { inside($dir, $_) } @roots;
	return @roots;
}

# The newest commits of the default branch, here and on the remote. Merges they
# do not contain are new, if their date is not before the retro. So one made
# before it in another clone and pulled later is not counted, and one rewritten
# after it (a rebase, an amended commit) counts again.
our @BRANCHES = (map({ "refs/heads/$_" } qw(main master trunk)), 'refs/remotes/origin/HEAD');
sub tips {
	my ($root) = @_;
	my %tips = map { $_ => 1 } split ' ', git($root, 'for-each-ref', '--format=%(objectname)', @BRANCHES) // '';
	return sort keys %tips;
}

# The options of a script, each at most once: a permission rule of the skill
# fixes the first ones, and a later one must not replace them.
sub options {
	my ($usage, @specs) = @_;
	my $parser = Getopt::Long::Parser->new(config => [qw(no_auto_abbrev no_ignore_case)]);
	my (%all, %want);
	my $fine = $parser->getoptions(map { my ($name) = /^(\w+)/; ($_ => sub { push @{ $all{$name} }, "$_[1]" }) } @specs);
	for my $name (keys %all) {
		die "--$name is given twice.\n" if @{ $all{$name} } > 1;
		$want{$name} = $all{$name}[0];
	}
	die "Usage: $usage" if !$fine || !$want{project};
	return %want;
}

# Letters outside ASCII keep their case: a path is bytes here.
sub same_case { return $^O =~ /cygwin|msys|MSWin|darwin/ ? lc $_[0] : $_[0] }

sub inside {
	my ($path, $root) = map { same_case(slashes($_)) } @_;
	$root =~ s{/+\z}{};
	return $path eq $root || index($path, "$root/") == 0;
}

# Main transcripts of the project and those of their agents, oldest change
# first. Folders are named after the directory with other characters replaced,
# so two directories can share one: the directory written in the file decides.
sub session_files {
	my ($since, @roots) = @_;
	my $home = $ENV{CLAUDE_CONFIG_DIR} || ($ENV{HOME} || $ENV{USERPROFILE} || '') . '/.claude';
	my $projects = slashes($home) . '/projects';
	my %changed;
	for my $file (map { list($_, qr/\.jsonl\z/) } list($projects, qr/^[^.]/)) {
		my $cwd = first_cwd($file);
		next if !defined $cwd || !grep { inside($cwd, $_) } @roots;
		(my $session = $file) =~ s/\.jsonl\z//;
		my @files = $file;
		File::Find::find({ no_chdir => 1, wanted => sub { push @files, $_ if /\.jsonl\z/ } }, "$session/subagents")
			if -d "$session/subagents";
		for (@files) {
			my $time = (stat)[9] // next;
			$changed{$_} = $time if $time >= $since;
		}
	}
	return sort { $changed{$a} <=> $changed{$b} || $a cmp $b } keys %changed;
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
# .../plugins/data/agent-retro-MARKETPLACE. The same folder can have two names.
sub own_data {
	my ($data) = @_;
	my ($parent, $name) = slashes($data) =~ m{^(.+)/([^/]+)/?\z} or return 0;
	return 0 if $name !~ /^agent-retro(?:-[\w-]+)?\z/ || -l "$parent/$name";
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
	die "This is not the data folder of agent-retro: $data\n" if !own_data($data);
	my $path = same_case(slashes($root));
	$path =~ s{/+\z}{};
	my ($name) = $path =~ m{([^/]+)\z};
	($name //= 'project') =~ s/[^A-Za-z0-9]+/-/g;
	return slashes($data) . "/$name-" . substr Digest::MD5::md5_hex($path), 0, 8;
}

sub load {
	my ($file) = @_;
	open my $in, '<:raw', $file or return {};
	local $/;
	my $value = eval { decode(<$in>) };
	return ref $value eq 'HASH' ? $value : {};
}

# Replaces the file in one step, so a reader never sees half of it.
sub keep {
	my ($file, $text) = @_;
	(my $dir = $file) =~ s{/[^/]*\z}{};
	File::Path::make_path($dir);
	open my $out, '>:raw', "$file.$$" or die "$file: $!\n";
	print {$out} ref $text ? encode($text) . "\n" : $text;
	close $out or die "$file: $!\n";
	rename "$file.$$", $file or die "$file: $!\n";
}

# Writes a new file. False when there is one: of several processes one wins.
sub create {
	my ($file, $text) = @_;
	(my $dir = $file) =~ s{/[^/]*\z}{};
	File::Path::make_path($dir);
	sysopen my $out, $file, O_CREAT | O_EXCL | O_WRONLY or return 0;
	binmode $out;
	print {$out} ref $text ? encode($text) . "\n" : $text;
	return close $out;
}

# The kept retros of a project, the one with the latest period last. Each has a
# file of its own that is never written again, so nothing can be lost. The
# decision of the user stands beside it.
sub retros {
	my ($store) = @_;
	my @retros;
	for my $file (list("$store/retros", qr/^[\d-]+\.json\z/)) {
		my $retro = load($file);
		if (!$retro->{until}) {
			warn "This kept retro cannot be read and is left out: $file\n";
			next;
		}
		($retro->{name}) = $file =~ m{([^/]+)\.json\z};
		$retro->{decision} = load("$store/decisions/$retro->{name}.json")->{text};
		push @retros, $retro;
	}
	return sort { $a->{until} <=> $b->{until} || $a->{name} cmp $b->{name} } @retros;
}

1;
