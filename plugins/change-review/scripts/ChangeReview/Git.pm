package ChangeReview::Git;

# Git access and the store of finished reviews, shared by every script.

use strict;
use warnings;
use Exporter 'import';
use File::Copy ();
use File::Spec ();
use File::Temp ();

our @EXPORT_OK = qw(git git_ok lines default_branch native slashes shown_name
	worktree_tree read_reviews add_review uncovered);

my @USUAL = ('main', 'master', 'trunk');

# On Windows this runs under the Perl of Git for Windows, whose paths
# (/c/work) mean nothing to Claude's file tools.
my %native;
sub native {
	my ($path) = @_;
	return $path if $^O !~ /cygwin|msys/ || $path =~ m{^[A-Za-z]:/};
	return $native{$path} //= do {
		open my $pipe, '-|', 'cygpath', '-m', $path or return $path;
		my $out = <$pipe> // $path;
		close $pipe;
		$out =~ s/\s+\z//;
		$out;
	};
}

sub slashes {
	my ($path) = @_;
	$path =~ s{\\}{/}g;
	return $path;
}

# The name of a file for a text. With control characters, line ends among them,
# it stands in quotes as git writes it: else it could add lines of its own.
sub shown_name {
	my ($name) = @_;
	my $control = qr/[\x00-\x1f\x7f]|\xc2[\x80-\x9f]|\xe2\x80[\xa8\xa9]/;
	return $name if $name !~ $control;
	$name =~ s/(["\\])/\\$1/g;
	$name =~ s/\n/\\n/g;
	$name =~ s/($control)/join '', map { sprintf '\\%03o', ord } split m{}, $1/ge;
	return "\"$name\"";
}

# Runs git in a directory. Returns its output, or undef when it failed.
sub git {
	my ($dir, @args) = @_;
	local $ENV{GIT_OPTIONAL_LOCKS} = 0;
	local $ENV{LC_ALL} = 'C';
	open my $saved, '>&', \*STDERR or return undef;
	open STDERR, '>', File::Spec->devnull or return undef;
	my $pid = open my $pipe, '-|', 'git', '-C', native($dir), '-c', 'core.quotepath=off', @args;
	open STDERR, '>&', $saved;
	return undef if !$pid;
	binmode $pipe;
	local $/;
	my $out = <$pipe>;
	close $pipe;
	return $? == 0 ? ($out // '') : undef;
}

sub git_ok { return defined git(@_) }

sub lines {
	my ($text) = @_;
	return defined $text ? grep { length } split /\r?\n/, $text : ();
}

sub default_branch {
	my ($dir, $remote) = @_;
	$remote //= 'origin';
	# One call for every candidate: starting git is slow on Windows.
	my %ref = map { /^(\S+) ?(\S*)/ ? ($1 => $2) : () } lines(git($dir, 'for-each-ref', '--format=%(refname) %(symref)',
		"refs/remotes/$remote/HEAD", map { ("refs/heads/$_", "refs/remotes/$remote/$_") } @USUAL));
	return $1 if ($ref{"refs/remotes/$remote/HEAD"} // '') =~ m{^refs/remotes/\Q$remote\E/(.+)};
	for my $name (@USUAL) {
		return $name if exists $ref{"refs/heads/$name"} || exists $ref{"refs/remotes/$remote/$name"};
	}
	my ($configured) = lines(git($dir, 'config', 'init.defaultBranch'));
	return $configured if defined $configured && git_ok($dir, 'rev-parse', '--verify', '--quiet', "refs/heads/$configured");
	# A repository without a commit has a branch name but no ref yet.
	my ($unborn) = lines(git($dir, 'symbolic-ref', '--short', 'HEAD'));
	return $unborn;
}

# The files as they are now, untracked ones included, as a git tree. Works on a
# copy of the index, so what the user has staged stays as it is.
sub worktree_tree {
	my ($dir) = @_;
	my ($top) = lines(git($dir, 'rev-parse', '--show-toplevel'));
	my ($index) = lines(git($dir, 'rev-parse', '--path-format=absolute', '--git-path', 'index'));
	return undef if !defined $top || !defined $index;
	my $tmp = File::Temp->newdir;
	my $copy = "$tmp/index";
	if (-e $index) {
		File::Copy::copy($index, $copy);
		# Git compares the times of files with that of the index: a newer copy
		# would hide an edit made in the same second as the last git command.
		my $time = int((stat $index)[9]);
		utime $time, $time, $copy;
	}
	local $ENV{GIT_INDEX_FILE} = native($copy);
	return undef if !git_ok($top, 'add', '-A', '.');
	my ($tree) = lines(git($top, 'write-tree'));
	return $tree;
}

sub store {
	my ($dir) = @_;
	my ($common) = lines(git($dir, 'rev-parse', '--path-format=absolute', '--git-common-dir'));
	return defined $common ? "$common/change-review" : undef;
}

# One line per review: time, status, base, head, tree. The last line for the
# same head and tree wins.
sub read_reviews {
	my ($dir) = @_;
	my $store = store($dir) // return ();
	open my $file, '<', "$store/reviews.tsv" or return ();
	my %last;
	# Not "while (<$file>)": that would overwrite the caller's $_.
	while (my $line = <$file>) {
		$line =~ s/\s+\z//;
		my ($time, $status, $base, $head, $tree) = split /\t/, $line;
		next if !defined $tree;
		$last{"$head $tree"} = {
			time => $time, status => $status, base => $base, head => $head, tree => $tree,
		};
	}
	return values %last;
}

sub add_review {
	my ($dir, $status, $base, $head, $tree) = @_;
	my $store = store($dir) // die "not a git repository\n";
	mkdir $store;
	open my $file, '>>', "$store/reviews.tsv" or die "cannot write $store/reviews.tsv: $!\n";
	print {$file} join("\t", time, $status, $base, $head, $tree), "\n";
	close $file or die "cannot write $store/reviews.tsv: $!\n";
	return "$store/reviews.tsv";
}

# Commits among @tips and not in @known that no passed review covers. A review
# covers a commit with the reviewed hash or the reviewed content (so a squash,
# a rebase onto the same base or a commit of reviewed files counts), and what
# lies between it and the base of that review. Merge commits are left out:
# their branches are checked instead.
sub uncovered {
	my ($dir, $tips, $known) = @_;
	my $log = git($dir, 'log', '--no-show-signature', '--topo-order', '--format=%H %T %P', @$tips, '--not', @$known);
	my (%parents, %tree, @order);
	for (lines($log)) {
		my ($commit, $tree, @parents) = split ' ';
		push @order, $commit;
		$tree{$commit} = $tree;
		$parents{$commit} = \@parents;
	}
	return () if !@order;
	my $reach = sub {
		my ($from, $stop) = @_;
		my (%seen, @queue);
		@queue = ($from);
		while (defined(my $commit = shift @queue)) {
			next if $seen{$commit} || !$parents{$commit} || $stop->{$commit};
			$seen{$commit} = 1;
			push @queue, @{ $parents{$commit} };
		}
		return \%seen;
	};
	my %covered;
	for my $review (grep { $_->{status} eq 'passed' } read_reviews($dir)) {
		for my $commit (@order) {
			next if $commit ne $review->{head} && $tree{$commit} ne $review->{tree};
			my $before = $reach->($review->{base}, {});
			%covered = (%covered, %{ $reach->($commit, $before) });
		}
	}
	return grep { !$covered{$_} && @{ $parents{$_} } < 2 } @order;
}

1;
