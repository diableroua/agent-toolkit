use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use POSIX ();
use Test::More;
use Sandbox;
use SpecSync::Json qw(decode);

my $key = 'ghp_' . 'Ab3dE6gH' x 5;

subtest 'one line of time' => sub {
	my $dir = project('time');
	commit_file($dir, '02 09:00', 'docs/idea.md', "Prices in dollars\n");
	commit_file($dir, '06 09:00', 'docs/idea.md', "Prices in dollars\nNOISE added by an agent\n");
	commit_file($dir, '06 09:01', 'docs/spec.md', "NOISE of the spec\n");
	write_file("$dir/note.txt", "A note\n");
	session($dir, 'aaaaaaaa-1', said('05 10:00', 'No, in euros'), said('07 10:00', 'And in pounds'));
	my $printed = gather($dir, '--doc', 'note.txt=2026-03-06', '--doc', 'docs/idea.md', '--spec', 'docs/spec.md');
	my $got = intent($printed);
	is_deeply([$got =~ /^## (\w+ \| \S+)/mg], ['D1 | 2026-03-02', 'M1 | 2026-03-05', 'D2 | 2026-03-06', 'M2 | 2026-03-07'],
		'documents and messages stand in the order of their days');
	like($got, qr/D1 .*document "docs\/idea.md"\n\n~ Prices in dollars\n\n/, 'a document has its first version and is not the user\'s words');
	unlike($got, qr/NOISE/, 'later changes and the spec are not in it');
	like($printed, qr/changed in 1 later commit\(s\): only its first version is read/, 'which is said');
	my $run = run_of($printed);
	unlike(join('', map { read_file($_) } glob "'$run/intent-*/*'"), qr/spec\.md|\Q$dir\E/, 'the reader of the intent does not learn where the project is');
	like(read_file("$run/project.md"), qr/^Folder: \Q$dir\E\n.*^- docs\/spec\.md$/ms, 'the other agents do');
	my $sources = decode(read_file("$run/sources.json"));
	is($sources->{M1}{time}, 1772704800, 'the time of each source is kept');

	my ($commit) = `git -C "$dir" log --format=%H -1 -- docs/idea.md` =~ /(\w+)/;
	like(intent(gather($dir, '--doc', "docs/idea.md\@$commit")), qr/~ NOISE added by an agent/, 'another version when it is asked for');
	git($dir, 'mv', 'docs/idea.md', 'docs/brief.md');
	commit_file($dir, '08 09:00', 'docs/brief.md');
	like(intent(gather($dir, '--doc', 'docs/brief.md')), qr/^## D1 \| 2026-03-02 09:00 .*\n\n~ Prices in dollars\n\n/m, 'the first version also under an older name');
	write_file("$dir/new.txt", "x\n");
	like(gather($dir, "--doc", "new.txt"), qr/not in git, so its day is the time of the file/, 'an uncertain day is said');

	$got = intent(gather($dir, '--since', '2026-03-06'));
	is_deeply([$got =~ /^\| (.*)$/mg], ['And in pounds'], 'only from a day on');
	like(gather($dir), qr/the project began on 2026-03-02, the history on this computer on 2026-03-05/, 'a gap in the history is said');
	commit_file($dir, '09 09:00', 'docs/decisions.md', "## 2026-03-01 Old\n");
	like(intent(gather($dir, '--decisions', 'docs/decisions.md')), qr/## J1 \| the entries have days of their own \| recorded decisions.*\n\n~ ## 2026-03-01 Old\n/, 'the journal of decisions');
};

subtest 'documents that would change the order of decisions' => sub {
	my $dir = project('late');
	commit_file($dir, '02 09:00', 'code.js', "x\n");
	session($dir, 'aaaaaaaa-1', said('05 10:00', 'In dollars'), said('06 10:00', 'No, in euros'));
	commit_file($dir, '07 09:00', 'brief.md', "In dollars\n");
	my $printed = gather($dir, '--doc', 'brief.md');
	like($printed, qr/^Note: brief\.md has a day after the first message, so it overrides .*Ask the user .*--doc brief\.md=DAY$/m, 'a brief that was committed late is reported');
	$printed = gather($dir, '--doc', 'brief.md=2026-03-01');
	unlike($printed, qr/after the first message/, 'and settled by its day');
	like(intent($printed), qr/## D1 .*## M1 /s);
	unlike(gather($dir, '--doc', 'brief.md=2026-03-06'), qr/after the first message/, 'also when it is a later one');

	commit_file($dir, '08 09:00', 'old-notes.md', join '', map { "Line $_ about dollars and cents\n" } 1 .. 20);
	unlink "$dir/old-notes.md";
	commit_file($dir, '09 09:00', 'new-notes.md', join '', map { "Line $_ about dollars and cents\n" } 1 .. 11, map { "x$_" } 1 .. 9);
	$printed = gather($dir, '--doc', 'new-notes.md=2026-03-01');
	like(intent($printed), qr/~ Line x1 about/, 'a similar file that was deleted is not the first version');
	unlike($printed, qr/older name/);
	git($dir, 'mv', 'brief.md', 'idea.md');
	commit_file($dir, '10 09:00', 'idea.md');
	like(gather($dir, '--doc', 'idea.md=2026-03-01'), qr/^  read under its older name brief\.md: .*\@COMMIT/m, 'a renamed one is, and that is said');
};

subtest 'how much there is to read' => sub {
	my $dir = project('much');
	session($dir, 'aaaaaaaa-1', claude('05 09:59', 'word ' x 700), said('05 10:00', 'yes'));
	write_file("$dir/big.md", 'x' x 99 . "\n");
	my $printed = gather($dir, '--doc', 'big.md=2026-03-01');
	like($printed, qr/^To read: 5 KB\. Words of the user: 1 KB, of Claude before them: 4 KB, documents and pasted text: 1 KB$/m, 'and whose words');
	unlike($printed, qr/much for one reader/);
	write_file("$dir/big.md", join "", map { "x" x 99 . "\n" } 1 .. 4000);
	like(gather($dir, '--doc', 'big.md=2026-03-01'), qr/^Note: this is much for one reader, .*--since DAY/m, 'before the agent starts');
};

subtest 'old runs' => sub {
	my $dir = project('old');
	session($dir, 'aaaaaaaa-1', said('05 10:00', 'Go'));
	my $first = run_of(gather($dir));
	my ($store) = $first =~ m{^(.*)/};
	my $day = sub { return POSIX::strftime('%Y%m%d-%H%M%S', localtime(time - $_[0] * 86_400)) };
	my %run = map { $_ => "$store/run-" . $day->($_) . '-abcd' } 29, 31;
	write_file("$_/intent-abcdefgh/part-01.md", 'x') for values %run;
	write_file("$store/other-20200101-000000-abcd/x", 'x');
	like(gather($dir), qr/^Deleted: 1 run\(s\) of this project older than 30 days/m, 'are deleted, as they hold messages');
	is_deeply([map { -e $_ ? 1 : 0 } $run{29}, $run{31}, $first, "$store/other-20200101-000000-abcd"], [1, 0, 1, 1], 'and nothing else');
};

subtest 'what is refused or not found' => sub {
	my $dir = project('empty');
	like(gather($dir), qr/^Nothing to read: no message of the user in 0 session/, 'no intent is said, not invented');
	like(gather($dir, '--doc', 'nothing.md'), qr/^There is no file nothing\.md/);
	write_file("$dir/a.docx", "PK\0\1");
	like(gather($dir, '--doc', 'a.docx'), qr/not a text\. Export it/);
	like(gather($dir, '--project', $dir), qr/--project is given twice/, 'what the permission rule fixed cannot be replaced');
	like(scalar run_script('gather.pl', '', '--data', home() . '/elsewhere', '--project', $dir), qr/not the data folder/);
};

subtest 'keys, long texts and other alphabets' => sub {
	my $dir = project('long');
	my $zhe = "\xd0\x96";
	session($dir, 'aaaaaaaa-1', claude('05 09:59', "Use $key?"), said('05 10:00', "The key is $key"), said('05 10:01', "$zhe " x 30_000));
	write_file("$dir/big.md", join '', map { "Line $_ of the document, password=hunter2x\n" } 1 .. 3000);
	my $printed = gather($dir, '--doc', 'big.md=2026-03-01');
	my ($folder) = $printed =~ /^Material: (.*)$/m;
	my @parts = map { read_file($_) } sort glob "'$folder/part-*.md'";
	my $got = join '', @parts;
	unlike("$printed$got", qr/\Q$key\E|hunter2x/, 'keys and passwords are masked everywhere');
	like($got, qr/^\| The key is \[masked\]\n.*\n> Use \[masked\]\?$/m);
	cmp_ok(scalar(@parts), '>', 3, 'a long intent comes in parts');
	is(scalar(grep { length > 41_000 } @parts), 0, 'that one call can read');
	like($parts[0], qr/\(Part 1 of ${\scalar @parts}: go on with part-02\.md\.\)\n\z/, 'each names the next');
	like($got, qr/^~ Line 3000 of/m, 'and nothing of a document is lost');
	like($got, qr/cut here: 20000 more characters/, 'a very long message is cut, and says so');
	ok(utf8::decode($got), 'no letter is cut in half');
	is(scalar(grep { !/^(?:[|>~]( |$)|$|#|\(Part|Claude's words|Pasted|The first char|A message marked|    )/ } split /\n/, $got), 0, 'every line of others is marked, also a very long one');
};

subtest 'PDF' => sub {
	my $dir = project('pdf');
	commit_file($dir, '01 09:00', 'plan.pdf', "%PDF first\n");
	commit_file($dir, '03 09:00', 'plan.pdf', "%PDF second\n");
	my $bin = home() . '/bin';
	write_file("$bin/pdftotext", "#!/bin/sh\nwhile [ \"\$#\" -gt 2 ]; do shift; done\necho \"Text of\"; cat \"\$1\"\nprintf 'page two\\fpassword=hunter2x'\n");
	chmod 0755, "$bin/pdftotext";
	chomp(my $unix = $^O =~ /cygwin|msys/ ? `cygpath -u '$bin'` : $bin);
	{
		local $ENV{PATH} = "$unix:$ENV{PATH}";
		like(intent(gather($dir, '--doc', 'plan.pdf')), qr/D1 \| 2026-03-01.*\n\n~ Text of\n~ %PDF first\n~ page two\n~ password=\[masked\]\n/, 'as text, in its first version');
		write_file("$bin/pdftotext", "#!/bin/sh\nexit 1\n");
		my $printed = gather($dir, '--doc', 'plan.pdf');
		like(intent($printed), qr/Read the file D1\.pdf in this folder/, 'without the tool the agent reads the pages');
		my ($folder) = $printed =~ /^Material: (.*)$/m;
		is(read_file("$folder/D1.pdf"), "%PDF first\n", 'of the first version');
		like($printed, qr/keys in it are not masked/, 'and the user is told');
	}
};

subtest 'the documents to choose from' => sub {
	my $dir = project('list');
	commit_file($dir, '02 09:00', 'b.md', 'x');
	commit_file($dir, '03 09:00', 'a.md', 'x');
	commit_file($dir, '04 09:00', 'b.md', 'y');
	write_file("$dir/.gitignore", "hidden.md\n");
	write_file("$dir/hidden.md", 'x');
	write_file("$dir/code.js", 'x');
	write_file("$dir/new.pdf", 'x');
	like(gather($dir, '--list'), qr/file\n2026-03-02 \| 2 \| b\.md\n2026-03-03 \| 1 \| a\.md\n\S+ \| not in git \| new\.pdf\n\z/, 'the oldest first, without code and ignored files');
};

done_testing();
