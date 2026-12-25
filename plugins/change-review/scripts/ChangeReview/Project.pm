package ChangeReview::Project;

# Remembers the state of the project before a review and finds what changed.
# The user may work meanwhile, so a change alone is no proof: only a file or
# link that names a copy made for a review shows that a review did it.

use strict;
use warnings;
use ChangeReview::Copy ();
use ChangeReview::Git qw(git worktree_tree);

my $COPIES = qr{change-review[\\/]+copy-\w{8}};

sub look {
	my ($repo, $folders, $walk) = @_;
	my $depth = 0;
	if (!$walk) {
		$walk = ChangeReview::Copy::walk($repo, $folders, depth => 2);
		$depth = 2;
	}
	my %is = (%{ $walk->{files} }, map { $_ => "link $walk->{links}{$_}" } keys %{ $walk->{links} });
	return { tree => worktree_tree($repo) // '', depth => $depth, is => \%is };
}

sub save {
	my ($file, $state) = @_;
	open my $out, '>:raw', $file or return;
	print {$out} "$state->{tree}\0$state->{depth}\0", map { "$_\0$state->{is}{$_}\0" } keys %{ $state->{is} };
	close $out;
}

# Returns the changed dependency files (with whether a review is named in
# them) and the changed files of the user, or undef without a saved state.
sub compare {
	my ($repo, $file, @copies) = @_;
	open my $in, '<:raw', $file or return undef;
	my ($tree, $depth, @pairs) = split /\0/, do { local $/; <$in> } // '', -1;
	close $in;
	pop @pairs;
	my %was = @pairs;
	my %result = (dependencies => {}, damaged => [], others => []);
	if ($depth ne 'none') {
		my $walk = ChangeReview::Copy::walk($repo, [ChangeReview::Copy::folders($repo)], depth => $depth);
		my %is = (%{ $walk->{files} }, map { $_ => "link $walk->{links}{$_}" } keys %{ $walk->{links} });
		for my $path (keys %is) {
			next if ($was{$path} // '') eq $is{$path};
			$result{dependencies}{$path} = $is{$path} =~ $COPIES || holds("$repo/$path", $COPIES) ? 1 : 0;
		}
		$result{dependencies}{$_} = 0 for grep { !exists $is{$_} } keys %was;
	}
	my $now = worktree_tree($repo) // '';
	my $names = join '|', map { quotemeta } @copies;
	for my $path (split /\0/, git($repo, 'diff', '--name-only', '-z', '--no-renames', $tree, $now) // '') {
		push @{ $result{ $names ne '' && holds("$repo/$path", qr/$names/) ? 'damaged' : 'others' } }, $path;
	}
	return \%result;
}

sub holds {
	my ($file, $pattern) = @_;
	return 0 if -l $file || !-f $file || -s _ > 5_000_000;
	open my $in, '<:raw', $file or return 0;
	local $/;
	return (<$in> // '') =~ $pattern;
}

# How to put the dependency folders right.
sub repair {
	my ($repo) = @_;
	my @known = (
		['pnpm-lock.yaml', 'pnpm install --force'], ['package-lock.json', 'npm ci'], ['yarn.lock', 'yarn install --force'],
		['bun.lock', 'bun install --force'], ['bun.lockb', 'bun install --force'], ['uv.lock', 'uv sync --reinstall'],
		['poetry.lock', 'poetry install --sync'], ['composer.lock', 'composer reinstall "*"'],
	);
	my @fit = map { $_->[1] } grep { -e "$repo/$_->[0]" } @known;
	return @fit ? join ' or ', @fit : 'install the dependencies again';
}

1;
