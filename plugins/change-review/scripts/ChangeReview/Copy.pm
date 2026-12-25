package ChangeReview::Copy;

# Lends the installed dependencies of a project to a copy of its code, and
# removes such a copy without following the links into the project.

use strict;
use warnings;
use Cwd ();
use File::Find ();
use File::Path ();
use ChangeReview::Git qw(git native slashes);

my $WINDOWS = $^O =~ /cygwin|msys|MSWin/;

# Links ignored dependency folders. Returns their names.
sub link_dependencies {
	my ($repo, $copy) = @_;
	my $ignored = git($repo, 'ls-files', '-z', '--others', '--ignored', '--exclude-standard', '--directory') // '';
	my (@names, @links);
	for my $folder (split /\0/, $ignored) {
		next if $folder !~ s{/\z}{} || $folder !~ m{(?:^|/)(node_modules|\.venv|venv|vendor)\z};
		my $kind = $1;
		(my $parent = "$copy/$folder") =~ s{/[^/]+\z}{};
		next if !-d $parent;
		push @names, $folder;
		if ($kind ne 'node_modules') {
			push @links, ["$copy/$folder", "$repo/$folder"];
			next;
		}
		# Link by link: a package of the project itself, which a workspace
		# links here, has to lead to the copy and not to the project.
		mkdir "$copy/$folder";
		for my $name (entries("$repo/$folder")) {
			if ($name =~ /^\@/) {
				mkdir "$copy/$folder/$name";
				push @links, map { package_link($repo, $copy, "$folder/$name/$_") } entries("$repo/$folder/$name");
			}
			elsif ($name !~ /^\.(?:cache|vite|vitest)/) {
				push @links, package_link($repo, $copy, "$folder/$name");
			}
		}
	}
	make_links($copy, @links);
	return @names;
}

# A link that the repository itself holds may lead out of the copy.
sub cut_links_out {
	my ($copy) = @_;
	my $home = Cwd::abs_path($copy);
	File::Find::find({ no_chdir => 1, wanted => sub {
		return if !-l $_;
		my $real = Cwd::abs_path($_);
		unlink $_ if !defined $real || index("$real/", "$home/") != 0;
	} }, $copy);
}

sub entries {
	my ($dir) = @_;
	opendir my $list, $dir or return ();
	return sort grep { !/^\.\.?\z/ && -d "$dir/$_" } readdir $list;
}

sub package_link {
	my ($repo, $copy, $path) = @_;
	my $real = native(Cwd::abs_path("$repo/$path") // return);
	my $home = native(Cwd::abs_path($repo));
	if (index(lc $real, lc "$home/") == 0 && (my $inside = substr $real, length "$home/") !~ m{(?:^|/)node_modules/}) {
		return -d "$copy/$inside" ? ["$copy/$path", "$copy/$inside"] : ();
	}
	return ["$copy/$path", $real];
}

sub make_links {
	my ($copy, @links) = @_;
	return if !@links;
	open my $list, '>:raw', "$copy.links" or return;
	print {$list} "$_->[0]\n" for @links;
	close $list;
	if (!$WINDOWS) {
		symlink $_->[1], $_->[0] for @links;
		return;
	}
	# Junctions need no special right, and one batch file makes them all.
	open my $batch, '>:raw', "$copy.cmd" or return;
	print {$batch} "\@chcp 65001 >nul\r\n";
	for (@links) {
		my ($from, $to) = map { (my $p = $_) =~ s{/}{\\}g; $p =~ s/%/%%/g; $p } @$_;
		print {$batch} "\@mklink /J \"$from\" \"$to\" >nul\r\n";
	}
	close $batch;
	local $ENV{MSYS2_ARG_CONV_EXCL} = '*';
	system 'cmd', '/c', "$copy.cmd";
	unlink "$copy.cmd";
}

# Removes a folder of the collector. The links go first; if one of them stays,
# so does the folder.
sub remove {
	my ($folder) = @_;
	if (open my $list, '<:raw', "$folder.links") {
		chomp(my @links = <$list>);
		close $list;
		for my $link (@links) {
			next if !-e $link && !-l $link;
			unlink $link or rmdir $link;
			return if -e $link || -l $link;
		}
		unlink "$folder.links";
	}
	File::Path::remove_tree($folder, { safe => 1, error => \my $ignored });
}

1;
