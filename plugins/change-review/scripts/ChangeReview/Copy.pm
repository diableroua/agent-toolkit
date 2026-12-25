package ChangeReview::Copy;

# Gives a copy of the code its own installed dependencies, and removes it.
#
# Package managers and test tools write into these folders even when they only
# run something. So nothing here may be a link into the project: files are
# copied, every link is made anew inside the copy, and a link that leads
# elsewhere is left out.

use strict;
use warnings;
use Cwd ();
use File::Copy ();
use File::Find ();
use File::Spec ();
use ChangeReview::Git qw(git native slashes);

our $WINDOWS = $^O =~ /cygwin|msys|MSWin/;
our ($MOST_FILES, $MOST_BYTES) = (120_000, 3 * 1024**3);
my $CACHE = qr/^(?:\.cache|\.vite|\.vite-temp|\.vitest|__pycache__)\z/;

# The ignored dependency folders of a project.
sub folders {
	my ($repo) = @_;
	my $ignored = git($repo, 'ls-files', '-z', '--others', '--ignored', '--exclude-standard', '--directory') // '';
	return grep { s{/\z}{} && m{(?:^|/)(?:node_modules|\.venv|venv|vendor)\z} && !-l "$repo/$_" } split /\0/, $ignored;
}

# Lists what is in these folders, following no link: files with size and time,
# links with their target, at every depth.
sub walk {
	my ($repo, $folders) = @_;
	my %found = (files => {}, links => {}, bytes => 0);
	my @queue = @$folders;
	while (defined(my $folder = shift @queue)) {
		opendir my $list, "$repo/$folder" or next;
		for my $name (readdir $list) {
			next if $name eq '.' || $name eq '..' || $name =~ $CACHE;
			my $path = "$folder/$name";
			my @stat = lstat "$repo/$path" or next;
			if (-l _) { $found{links}{$path} = readlink("$repo/$path") // '' }
			elsif (-d _) { push @queue, $path }
			else {
				$found{files}{$path} = "$stat[7] $stat[9]";
				$found{bytes} += $stat[7];
			}
		}
	}
	return \%found;
}

# Copies the folders. Returns undef, or why it was not possible.
sub copy_dependencies {
	my ($repo, $copy, $folders, $walk) = @_;
	return 'there are more than ' . $MOST_FILES . ' files' if keys %{ $walk->{files} } > $MOST_FILES;
	my $size = sprintf '%.1f GB', $walk->{bytes} / 1024**3;
	return "they take $size" if $walk->{bytes} > $MOST_BYTES;
	my $free = free_space($copy);
	return "they take $size and the disk is nearly full" if defined $free && $free < $walk->{bytes} + 1024**3;
	my @wanted = grep { (my $parent = "$copy/$_") =~ s{/[^/]+\z}{}; -d $parent } @$folders;
	if (!copy_files($repo, $copy, @wanted)) {
		remove_folder("$copy/$_") for @wanted;
		return 'copying them failed';
	}
	my $in = join '|', map { quotemeta } @wanted;
	return undef if $in eq '';
	my @links;
	for my $path (sort grep { m{^(?:$in)/} } keys %{ $walk->{links} }) {
		my $target = $walk->{links}{$path};
		my $inside = inside($repo, $path, $target);
		if (!defined $inside) {
			# The interpreter of a virtual environment is a program of the system.
			next if $path =~ m{(?:^|/)\.?venv/bin/python[\d.]*\z} && -l "$copy/$path";
			unlink "$copy/$path";
			next;
		}
		next if -l "$copy/$path" && $target !~ m{^/};
		unlink "$copy/$path";
		push @links, ["$copy/$path", "$copy/$inside"];
	}
	make_links($copy, @links);
	point_to_copy($repo, $copy, "$copy/$_") for grep { m{^(?:$in)/} && names_places($_) } keys %{ $walk->{files} };
	return undef;
}

# Files in which package managers write down where the project is.
sub names_places {
	my ($path) = @_;
	return $path =~ m{/\.bin/[^/]+\z
		|/node_modules/\.[^/]+\.(?:yaml|yml|json)\z|^node_modules/\.[^/]+\.(?:yaml|yml|json)\z
		|/?\.?venv/(?:bin|Scripts)/[^/]+\z|/?\.?venv/pyvenv\.cfg\z
		|/site-packages/(?:[^/]+\.(?:pth|egg-link)|__editable__[^/]*\.py|[^/]+\.dist-info/direct_url\.json)\z}x;
}

sub point_to_copy {
	my ($from, $to, $file) = @_;
	return if -l $file || !-f $file;
	if ($file =~ m{/Scripts/(?!python)[^/]+\.exe\z}i) {
		# These launchers hold the path of the project's Python inside.
		unlink $file;
		return;
	}
	return if -s $file > 5_000_000;
	open my $in, '<:raw', $file or return;
	my $text = do { local $/; <$in> } // '';
	close $in;
	return if $text =~ /\0/ || !replace_path(\$text, $from, $to);
	chmod 0644 | (stat $file)[2] & 0777, $file;
	open my $out, '>:raw', $file or do { unlink $file; return };
	print {$out} $text;
	close $out;
}

# Which folder a path means. The same folder has many names: C:/Users/RUNNER~1
# and C:/Users/runneradmin, a junction, a substituted drive, /tmp and
# /private/tmp. So folders are compared by what the file system says.
sub identity {
	my ($path) = @_;
	# For the drive itself "C:" would mean its current folder.
	$path .= '/' if $path =~ /^[A-Za-z]:\z/;
	my @stat = stat $path or return '';
	return "$stat[0]:$stat[1]";
}

# Splits an absolute path at the folder $home, whatever name it has there.
# Returns the length of that name, or undef when the path is not in it.
sub reaches {
	my ($path, $home) = @_;
	while ($path =~ m{(?=[\\/\s]|\z)}g) {
		my $end = $-[0];
		next if !$end;
		# At a blank the name of a folder may go on, or an argument begins.
		next if substr($path, $end) =~ m{^(\s[^\\/]*)} && -e substr($path, 0, $end) . $1;
		my $folder = slashes(substr $path, 0, $end);
		# How launchers for WSL and Cygwin name a drive.
		$folder =~ s{^/(?:mnt|proc/cygdrive)(?=/[a-z](?:/|\z))}{} if $WINDOWS;
		return $end if identity($folder) eq $home;
	}
	return undef;
}

# Replaces a folder in a text by another, in every way of writing it: C:\a,
# C:\\a, C:/a, /c/a, and by any other name that the folder has.
sub replace_path {
	my ($text, $from, $to) = @_;
	my $home = identity($from);
	return 0 if $home eq '';
	my ($drive, $rest) = native($to) =~ m{^([A-Za-z]:)?/?(.*)};
	my $start = $WINDOWS ? qr{(?<![A-Za-z])[A-Za-z]:(?=[\\/])|(?<![\w.\\/~-])/(?=\w)} : qr{(?:(?<=://)|(?<![\w.\\/~-]))/(?=[^/\s])};
	my $count = 0;
	my $new = '';
	my $done = 0;
	while ($$text =~ /$start/g) {
		my $at = $-[0];
		next if $at < $done;
		# A path ends at a quote, a line end or what separates lists of paths.
		my $colon = substr($$text, $at, 2) =~ /:/ ? 2 : 0;
		my ($path) = substr($$text, $at + $colon, 4000) =~ /^([^"'`<>|*?;:\r\n\0]*)/;
		$path = substr($$text, $at, $colon) . $path;
		(my $single = $path) =~ s{\\\\}{\\}g;
		my $length = reaches($single, $home) // next;
		my $slash = $path =~ m{(\\\\|\\|/)} ? $1 : '/';
		# The same length in the text, where separators may be doubled.
		my $old = '';
		for ($path =~ m{\\\\|.}gs) {
			last if length($old =~ s{\\\\}{\\}gr) >= $length;
			$old .= $_;
		}
		my $name = $drive && !$colon ? '/' . lc(substr $drive, 0, 1) . "/$rest" : ($drive // '') . "/$rest";
		$name = "$1$name" if $drive && !$colon && $path =~ m{^(/(?:mnt|proc/cygdrive))/[a-z]/};
		$name = join $slash, split m{/}, $name if $colon;
		$new .= substr($$text, $done, $at - $done) . $name;
		$done = $at + length $old;
		pos($$text) = $done;
		$count++;
	}
	$$text = $new . substr $$text, $done if $count;
	return $count;
}

# Where a link of the project leads, as a path in the project; undef outside.
sub inside {
	my ($repo, $path, $target) = @_;
	$target = slashes($target);
	if ($target !~ m{^(?:/|[A-Za-z]:/)}) {
		(my $dir = "$repo/$path") =~ s{/[^/]+\z}{};
		$target = "$dir/$target";
	}
	my @parts;
	for (split m{/+}, $target) {
		next if $_ eq '.';
		if ($_ eq '..') { pop @parts } else { push @parts, $_ }
	}
	$target = join '/', @parts;
	my $length = reaches($target, identity($repo)) // return undef;
	return $length < length $target ? substr $target, $length + 1 : undef;
}

sub free_space {
	my ($dir) = @_;
	open my $pipe, '-|', 'df', '-Pk', $dir or return undef;
	my @lines = <$pipe>;
	close $pipe;
	return ($lines[-1] // '') =~ /\s\d+\s+\d+\s+(\d+)\s+\d+%/ ? $1 * 1024 : undef;
}

sub copy_files {
	my ($repo, $copy, @folders) = @_;
	if ($WINDOWS) {
		my @lines = map {
			my ($from, $to) = map { for_cmd($_) } "$repo/$_", "$copy/$_";
			("robocopy \"$from\" \"$to\" /E /XJ /MT:32 /R:0 /W:0 /XD .cache .vite .vite-temp .vitest __pycache__ >nul",
				'if errorlevel 8 exit /b 8');
		} @folders;
		return run_batch($copy, @lines, 'exit /b 0');
	}
	for my $folder (@folders) {
		mkdir "$copy/$folder";
		opendir my $list, "$repo/$folder" or return 0;
		my @names = map { "$repo/$folder/$_" } grep { $_ ne '.' && $_ ne '..' && $_ !~ $CACHE } readdir $list;
		while (my @some = splice @names, 0, 200) {
			# Shares the blocks where the file system can.
			my @how = $^O eq 'darwin' ? (['-cRp'], ['-Rp']) : (['-a', '--reflink=auto'], ['-a']);
			my $done = 0;
			for my $how (@how) {
				$done = quiet('cp', @$how, @some, "$copy/$folder/") and last;
			}
			return 0 if !$done;
		}
	}
	return 1;
}

# Both commands take away a link and leave what it leads to. Perl's own
# remove_tree needs ten minutes for the thirty thousand files of a workspace.
sub remove_folder {
	my ($folder) = @_;
	return if !-d $folder;
	if ($WINDOWS) { run_batch($folder, 'rd /S /Q "' . for_cmd(native($folder)) . '" 2>nul') }
	else { quiet('rm', '-rf', '--', $folder) }
}

sub quiet {
	open my $saved, '>&', \*STDERR or return 0;
	open STDERR, '>', File::Spec->devnull;
	my $failed = system @_;
	open STDERR, '>&', $saved;
	return !$failed;
}

sub for_cmd { (my $p = $_[0]) =~ s{/}{\\}g; $p =~ s/%/%%/g; return $p }

sub run_batch {
	my ($copy, @lines) = @_;
	open my $batch, '>:raw', "$copy.cmd" or return 0;
	print {$batch} map { "\@$_\r\n" } 'chcp 65001 >nul', @lines;
	close $batch;
	local $ENV{MSYS2_ARG_CONV_EXCL} = '*';
	my $failed = system 'cmd', '/c', native("$copy.cmd");
	unlink "$copy.cmd";
	return !$failed;
}

# Junctions need no special right on Windows; one batch file makes them all.
sub make_links {
	my ($copy, @links) = @_;
	return if !@links;
	if (!$WINDOWS) {
		symlink $_->[1], $_->[0] for @links;
		return;
	}
	my @lines;
	for (@links) {
		if (-f $_->[1]) { File::Copy::copy($_->[1], $_->[0]); next }
		my ($from, $to) = map { for_cmd($_) } @$_;
		push @lines, "mklink /J \"$from\" \"$to\" >nul";
	}
	run_batch($copy, @lines) if @lines;
}

# A second copy for the same review borrows the packages of the first one. What
# tools rewrite is still its own: node_modules, .bin and the state files.
sub borrow_dependencies {
	my ($first, $copy, @folders) = @_;
	my (@links, @whole);
	for my $folder (@folders) {
		(my $parent = "$copy/$folder") =~ s{/[^/]+\z}{};
		next if !-d $parent || !-d "$first/$folder";
		# Python and PHP find the project from the place of the package.
		if ($folder !~ /node_modules\z/) { push @whole, $folder; next }
		mkdir "$copy/$folder";
		for my $name (entries("$first/$folder")) {
			if ($name eq '.bin') {
				mkdir "$copy/$folder/.bin";
				for my $file (all("$first/$folder/.bin")) {
					my $from = "$first/$folder/.bin/$file";
					if (-l $from) { symlink readlink($from), "$copy/$folder/.bin/$file"; next }
					File::Copy::copy($from, "$copy/$folder/.bin/$file");
					chmod((stat $from)[2] & 0777, "$copy/$folder/.bin/$file");
					point_to_copy($first, $copy, "$copy/$folder/.bin/$file");
				}
			}
			elsif ($name =~ /^\@/) {
				mkdir "$copy/$folder/$name";
				push @links, map { package_link($first, $copy, "$folder/$name/$_") } entries("$first/$folder/$name");
			}
			elsif ($name !~ $CACHE) { push @links, package_link($first, $copy, "$folder/$name") }
		}
	}
	make_links($copy, @links);
	copy_dependencies($first, $copy, \@whole, walk($first, \@whole)) if @whole;
}

# A package of the project itself has to lead to this copy.
sub package_link {
	my ($first, $copy, $path) = @_;
	my $real = native(Cwd::abs_path("$first/$path") // return);
	my $inside = inside($first, $path, $real) // return;
	return ["$copy/$path", $real] if $inside =~ m{(?:^|/)node_modules/};
	return -d "$copy/$inside" ? ["$copy/$path", "$copy/$inside"] : ();
}

sub all {
	my ($dir) = @_;
	opendir my $list, $dir or return ();
	return sort grep { !/^\.\.?\z/ } readdir $list;
}

sub entries {
	my ($dir) = @_;
	return grep { -d "$dir/$_" } all($dir);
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

# Removes a folder of the collector without following a link. An earlier
# version linked into projects: those links go first, or the folder stays.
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
	unlink "$folder.project";
	remove_folder($folder);
}

1;
