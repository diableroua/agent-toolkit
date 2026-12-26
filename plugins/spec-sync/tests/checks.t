use strict;
use warnings;
use utf8;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Sandbox;

sub bytes { my ($text) = @_; utf8::encode($text); return $text }

subtest 'the journal repeats nothing private' => sub {
	my $dir = project('journal');
	commit_file($dir, '01 09:00', 'idea.md', "The document says that every price has to be shown in euros and cents.\n");
	session($dir, 'aaaaaaaa-1', claude('05 09:59', 'Shall I send the old customers of the shop a letter about it before May?'),
		said('05 10:00', "Take euros because my brother in law in Vienna\nalways complains about the dollars"), said('05 10:01', bytes('Округляй вниз потому что бухгалтер иначе каждый месяц ругается со мной')));
	gather($dir, '--doc', 'idea.md');
	my $check = sub {
		write_file("$dir/docs/decisions.md", bytes($_[0]));
		return run_script('check-journal.pl', '', '--data', data(), '--project', $dir, 'docs/decisions.md');
	};
	my $good = "# Decisions\n\n## 2026-03-05 Euros\n\n- What: prices in euros\n- **Why:** complaints about dollars\n- Replaces: dollars\n";
	my ($out, $failed) = $check->($good);
	like($out, qr/^Entries in the default form: 1\nNo problem found/, 'words of its own');
	is($failed, 0);
	($out, $failed) = $check->("$good\nBecause My Brother in law in Vienna Always complains, so euros\n");
	like($out, qr/^line 9 repeats a private message word for word/m, 'a quote, also over the end of a line and in other case');
	is($failed, 1);
	like(($check->("$good\nШеф сказал: округляй вниз, потому что бухгалтер иначе каждый месяц ругается\n"))[0], qr/line 9 repeats/, 'in any alphabet');
	like(($check->("$good\nsend the old customers of the shop a letter about it\n"))[0], qr/line 9 repeats/, 'nor what Claude said to the user');
	run_script("save.pl", "10 documents, nobody has to know what somebody read years ago\n", "--data", data(), "--project", $dir, "--as", "answers");
	like(($check->("$good\nNobody has to know what somebody read years ago\n"))[0], qr/line 9 repeats/, "nor the answers of this run");
	unlike(($check->("$good\nmy brother in law in Vienna likes it\nevery price has to be shown in euros and cents\n"))[0], qr/repeats/, 'a few common words, or a document, are no quote');
	like(($check->("$good\npassword=hunter2x\nC:\\Users\\somebody\\shop\n"))[0], qr/line 9 holds .* a key .*\nline 10 names a home folder/, 'keys and home folders');
	like(($check->("## 2026-03-05 Euros\n- What: x\n- Why:\n\n## 2026-13-05 Later\n- What: x\n- Why: x\n- Replaces: x\n"))[0],
		qr/"2026-03-05 Euros" has no line "Why:"\n"2026-03-05 Euros" has no line "Replaces:"\n"2026-13-05 Later" has no such day/, 'the form');
	like(($check->("ADR 1: euros\n"))[0], qr/^No entry has the default form, so the form was not checked\.\nNo problem/, 'a form of the project\'s own is accepted');
};

subtest 'documentation points to what exists' => sub {
	my $dir = project('docs');
	write_file("$dir/src/price.js", "export function total() {\n\treturn 1;\n}\n");
	write_file("$dir/docs/decisions.md", bytes("# Decisions\n\n## 2026-03-05 Euros, not dollars\n\n## Почему вниз?\n"));
	my $commit = commit_file($dir, '05 10:00', 'README.md', "# Shop\n");
	my $check = sub {
		write_file("$dir/docs/guide.md", bytes($_[0]));
		return scalar run_script('check-doc.pl', '', '--data', data(), '--project', $dir, 'docs/guide.md');
	};
	my $head = 'Describes commit `' . substr($commit, 0, 8) . "`.\n\n";
	like($check->($head . <<'GOOD'), qr/^References checked: 10\nNo problem found/, 'all forms of a reference');
See `src/price.js` (`total`), `src/price.js:3`, `price.js`, [the code](../src/price.js#L1-L3), [why](decisions.md#2026-03-05-euros-not-dollars),
[why down](decisions.md#почему-вниз), [start](/README.md), [above](#top-part), `src/` and `./src/price.js`, `price.total`, `a/b`, `GET /api`, [web](https://example.com/x.md).

# Top part

    ```
    ```
```
`src/no.js` in an example
```
Also `docs/decisions.md`.
GOOD
	my $out = $check->($head . "`src/no.js`\n[x](../src/no.js) and [y](../../../outside)\n`src/price.js:4`\n[z](../src/price.js#L9)\n`src/price.js` (`sum`)\n[w](decisions.md#dollars)\n`no.js` (`total`)\n");
	is_deeply([$out =~ /^docs\/guide\.md:(\d+: .*)$/mg], ['3: there is no src/no.js (right only if the program creates it)', '4: there is no ../src/no.js', '4: there is no ../../../outside', '5: src/price.js has no line 4',
		'6: src/price.js has no line 9', '7: src/price.js does not hold "sum"', '8: docs/decisions.md has no heading #dollars', '9: there is no no.js (right only if the program creates it)'], 'each broken one with its line');
	like($out, qr/^Problems: 8$/m);
	like($check->("`src/price.js`\n"), qr/names no commit that it describes/);
	like($check->("Commit `0123456789`: `src/price.js`\n"), qr/there is no commit 0123456789/);
	write_file("$dir/.gitignore", "out/\n");
	like($check->("$head`src/list.csv:1` and `out/list.csv:1`\n"), qr/^docs\/guide\.md:3: there is no src\/list\.csv.*\nProblems: 1$/m, "a file that git ignores may be one that the program writes");
	write_file("$dir/README.md", "# Shop, corrected\n");
	like($check->("${head}[start](../README.md)\n"), qr/No problem found/, "documents are corrected together");
	write_file("$dir/src/price.js", "export function total() {}\n");
	like($check->("$head`src/price.js`\n"), qr/changed since commit \w+: src\/price\.js/, 'a document that is older than the code it names');
	like($check->("$head`docs/decisions.md`\n"), qr/No problem found/, 'other changes do not matter');
};

done_testing();
