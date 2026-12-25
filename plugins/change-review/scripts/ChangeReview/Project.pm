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
	return { tree => worktree_tree($repo) // '', is => state_of($repo, $folders, $walk) };
}

# Every file, every link with its target, and the folders themselves.
sub state_of {
	my ($repo, $folders, $walk) = @_;
	my %is = (%{ $walk->{files} }, map { $_ => "link $walk->{links}{$_}" } keys %{ $walk->{links} });
	for my $folder (@$folders) {
		$is{$folder} = -l "$repo/$folder" ? 'link ' . readlink "$repo/$folder" : 'folder' if -l "$repo/$folder" || -d _;
	}
	return \%is;
}

# Links that already lead into a copy: an earlier version of this plugin let
# package managers do that to a project.
sub damaged_before {
	my ($walk) = @_;
	return sort grep { $walk->{links}{$_} =~ $COPIES } keys %{ $walk->{links} };
}

sub save {
	my ($file, $state) = @_;
	open my $out, '>:raw', $file or return;
	print {$out} "$state->{tree}\0", map { "$_\0$state->{is}{$_}\0" } keys %{ $state->{is} };
	close $out;
}

# Returns the changed dependency files (with whether a review is named in
# them) and the changed files of the user, or undef without a saved state.
sub compare {
	my ($repo, $file, @copies) = @_;
	open my $in, '<:raw', $file or return undef;
	my ($tree, @pairs) = split /\0/, do { local $/; <$in> } // '', -1;
	close $in;
	pop @pairs;
	my %was = @pairs;
	my %result = (dependencies => {}, damaged => [], others => []);
	my %folders = map { $_ => 1 } ChangeReview::Copy::folders($repo), grep { $was{$_} eq 'folder' } keys %was;
	my $is = state_of($repo, [keys %folders], ChangeReview::Copy::walk($repo, [grep { !-l "$repo/$_" } keys %folders]));
	for my $path (keys %$is) {
		next if ($was{$path} // '') eq $is->{$path};
		$result{dependencies}{$path} = $is->{$path} =~ $COPIES || holds("$repo/$path", $COPIES) ? 1 : 0;
	}
	$result{dependencies}{$_} = 0 for grep { !exists $is->{$_} } keys %was;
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

# How to put the dependency folders right. Installing over them is not enough:
# package managers keep links that they take for their own.
sub repair {
	my ($repo) = @_;
	my @known = (
		['pnpm-lock.yaml', 'pnpm install'], ['package-lock.json', 'npm ci'], ['yarn.lock', 'yarn install'],
		['bun.lock', 'bun install'], ['bun.lockb', 'bun install'], ['uv.lock', 'uv sync'],
		['poetry.lock', 'poetry install'], ['composer.lock', 'composer install'],
	);
	my @fit = map { $_->[1] } grep { -e "$repo/$_->[0]" } @known;
	my %folders = map { $_ => 1 } ChangeReview::Copy::folders($repo), grep { -l "$repo/$_" } qw(node_modules vendor .venv venv);
	my $remove = $ChangeReview::Copy::WINDOWS ? 'rd /S /Q FOLDER in cmd (not Remove-Item of Windows PowerShell, which can follow links)' : 'rm -rf FOLDER';
	return "To repair, remove these dependency folders and install again. Installing over them, even with --force, can leave links into the copy.\n"
		. "  1. Remove the links first and follow none of them: $remove takes a link away without touching what it leads to.\n"
		. join('', map { "       $_\n" } sort keys %folders)
		. '  2. ' . (@fit ? 'Run ' . join ' or ', @fit : 'Install the dependencies again') . ".\n"
		. "  3. Only then delete the temporary copy.\n";
}

1;
