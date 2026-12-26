package Sandbox;

# Invented projects in a temporary folder, and runs of the script.

use strict;
use warnings;
use Cwd ();
use Exporter 'import';
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Temp ();
use Time::HiRes qw(time sleep);

our @EXPORT = qw(write_file read_file project mutant start run mutate wait_for leftovers other_name repo git proof $WINDOWS $SCRIPT $LIMIT $CHECK $top $data);

our $WINDOWS = $^O =~ /cygwin|msys/;
our $SCRIPT = Cwd::abs_path(dirname(__FILE__) . '/../../scripts/mutate.pl');
# Not "my": no sub uses it, so it would be deleted at once.
our $tmp = File::Temp->newdir;
our $top = Cwd::abs_path("$tmp");
our $data = "$top/plugin data";
delete $ENV{CLAUDE_CODE_SESSION_ID};
our $LIMIT = "sub allowed {\n\tmy (\$count) = \@_;\n\treturn \$count <= 10;\n}\n1;\n";
our $CHECK = "require './limit.pl';\nprint \"accepts the tenth: \", (allowed(10) ? 'yes' : 'BROKEN'), \"\\n\";\nexit(allowed(10) ? 0 : 1);\n";
my $number = 0;

sub write_file {
	my ($path, $text) = @_;
	open my $out, '>:raw', $path or die "$path: $!";
	print {$out} $text;
	close $out;
}

sub read_file {
	open my $in, '<:raw', $_[0] or return undef;
	local $/;
	return <$in> // '';
}

# A project whose folder has a space and letters of another script.
sub project {
	my ($text) = @_;
	my $dir = "$top/my shop \xd0\xb6\xc3\xa9 " . ++$number;
	make_path("$dir/.git");
	write_file("$dir/limit.pl", $text // $LIMIT);
	write_file("$dir/check.pl", $CHECK);
	return $dir;
}

# The same as a git repository with a commit on main, on a branch "limit" that
# has a commit of its own.
$ENV{GIT_CONFIG_NOSYSTEM} = 1;
$ENV{GIT_CONFIG_GLOBAL} = "$top/gitconfig";
write_file("$top/gitconfig", "[user]\n\tname = Test\n\temail = test\@example.com\n[init]\n\tdefaultBranch = main\n[core]\n\tautocrlf = false\n");
sub repo {
	my $dir = project();
	rmdir "$dir/.git";
	write_file("$dir/.gitignore", "input\nsaid\n");
	git($dir, 'init', '-q');
	git($dir, 'add', '-A');
	git($dir, 'commit', '-q', '-m', 'Start');
	git($dir, 'checkout', '-q', '-b', 'limit');
	write_file("$dir/notes.md", "The tenth is allowed.\n");
	git($dir, 'add', '-A');
	git($dir, 'commit', '-q', '-m', 'Notes');
	return $dir;
}

sub git {
	my ($dir, @args) = @_;
	open my $pipe, '-|', 'git', '-C', $dir, @args or die "git: $!";
	local $/;
	my $out = <$pipe> // '';
	close $pipe or die "git @args failed\n";
	return $out =~ s/\s+\z//r;
}

# Runs proof.pl.
sub proof {
	my ($dir, $input, @args) = @_;
	local $SCRIPT = $SCRIPT =~ s/mutate\.pl\z/proof.pl/r;
	return run($dir, $input, @args);
}

sub mutant {
	my ($old, $new, $words, $name) = @_;
	return '<<<<<<< ' . ($name // 'a wrong limit') . "\n$old\n=======\n$new\n>>>>>>> " . ($words // '') . "\n";
}

sub start {
	my ($dir, $input, @args) = @_;
	write_file("$dir/input", $input);
	my $pid = fork // die;
	return $pid if $pid;
	chdir $dir;
	open STDIN, '<', "$dir/input";
	open STDOUT, '>', "$dir/said";
	open STDERR, '>&', \*STDOUT;
	exec $^X, $SCRIPT, '--data', $data, @args;
}

sub run {
	my ($dir, @more) = @_;
	waitpid start($dir, @more), 0;
	return (read_file("$dir/said"), $? >> 8);
}

sub mutate {
	my ($dir, $input, @args) = @_;
	return run($dir, $input, '--file', 'limit.pl', @args ? @args : ('--', $^X, 'check.pl'));
}

sub wait_for {
	my ($true) = @_;
	for (1 .. 300) { return 1 if $true->(); sleep 0.05 }
	return 0;
}

# The folder for temporary files has two names in Git Bash. Elsewhere this gives
# the name it gets.
sub other_name {
	my ($dir) = @_;
	return $dir if !$WINDOWS;
	chomp(my $name = `cygpath -m '$dir'`);
	$name =~ s{^(\w):}{/\l$1};
	return $name ne $dir ? $name : Cwd::abs_path(`cygpath -m '$dir'` =~ s/\n//r);
}

sub leftovers { return grep { !m{/lock\z} } glob "'$data/running'/*/*" }

END { chdir '/' }

1;
