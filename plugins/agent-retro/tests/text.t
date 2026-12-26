use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Sandbox;
use AgentRetro::Json qw(encode decode);
use AgentRetro::Text qw(mask quote name moment epoch);

subtest 'JSON' => sub {
	is_deeply(decode(' {"a" : [1, -2.5, 1e3, true, false, null, {}, []], "b": "x"} '), { a => [1, -2.5, 1000, 1, 0, undef, {}, []], b => 'x' }, 'values');
	is(decode('"q\"\\\\\/\n\u0416\ud83d\ude00\ud800!"'), "q\"\\/\n\xd0\x96\xf0\x9f\x98\x80\xef\xbf\xbd!", 'escapes, pairs and half a pair, as UTF-8');
	is(length decode('"' . 'a\n' x 100_000 . '"'), 200_000, 'a string with more escapes than a pattern may repeat');
	for my $broken ('', '{', '{"a"}', '{"a":1', '[1,]', '"open', '{"a":1} x', '"\x"', 'nul') {
		ok(!eval { decode($broken); 1 }, "refuses $broken");
	}
	my $value = { text => "a\"\\\n\x01\xd0\x96", list => [1, '01', 2.5, undef, '-'], '' => {} };
	is_deeply(decode(encode($value)), $value, 'what is written is read back');
};

subtest 'keys, tokens and passwords are masked' => sub {
	# Put together here, so that no scanner takes them for real ones.
	my $random = 'Ab3dE6gH' x 5;
	for my $secret ("sk-ant-$random", "ghp_$random", "github_pat_$random", 'AKIA' . 'ABCDEFGH12345678', "xoxb-$random", 'eyJhbGciOiJI' . '.eyJzdWIiOiIx.c2ln', $random, '0123456789abcdef' x 4) {
		unlike(mask("before $secret after"), qr/\Q$secret\E/, substr $secret, 0, 12);
		like(mask("before $secret after"), qr/^before .*\[masked\] after$/, 'and nothing else');
	}
	is(mask('curl -H "Authorization: Bearer abc.123-xyz"'), 'curl -H "Authorization: Bearer [masked]"');
	is(mask('postgres://shop:hunter2@db/x'), 'postgres://shop:[masked]@db/x');
	is(mask('DB_PASSWORD=hunter2 npm start'), 'DB_PASSWORD=[masked] npm start');
	is(mask('{"api_key": "hunter2"}'), '{"api_key": [masked]}');
	is(mask("x\n-----BEGIN RSA PRIVATE KEY-----\nabc\n-----END RSA PRIVATE KEY-----\ny"), "x\n[masked]\ny");
	my %masked = (
		'SECRET_KEY=hunter2 x' => 'SECRET_KEY=[masked] x', 'JWT_SECRET_KEY=hunter2' => 'JWT_SECRET_KEY=[masked]', 'jwtSecretKey: hunter2' => 'jwtSecretKey: [masked]',
		'Pwd=hunter2;' => 'Pwd=[masked];', 'DB_PASS=hunter2' => 'DB_PASS=[masked]',
		'login --password hunter2 -v' => 'login --password [masked] -v', 'x --api-key=hunter2' => 'x --api-key=[masked]', 'curl -u me:hunter2 x' => 'curl -u me:[masked] x',
		'https://abcTOKEN@github.com/a/b' => 'https://[masked]@github.com/a/b', 'https://x.org/a?key=abc&b=1' => 'https://x.org/a?key=[masked]&b=1',
		'https://hooks.example.com/services/T0/B0/abc now' => 'https://hooks.example.com/[masked] now',
		'https://example.com/api/webhooks/12/abc-d' => 'https://example.com/api/webhooks/[masked]', 'https://api.example.org/bot12:ab-c/send' => 'https://api.example.org/bot[masked]/send',
		'key wJalrXUtnFEMI/K7MDENG/bPxRfiCYzzzzzzzKEY!' => 'key [masked]!',
		'Authorization: Basic dXNlcjpwYXNz' => 'Authorization: Basic [masked]', 'Authorization: hunter two' => 'Authorization: [masked]', 'Basic dXNlcjpwYXNzd29y' => 'Basic [masked]',
		'token: ab12cd34' => 'token: [masked]', 'credentials = "two words"' => 'credentials = [masked]', 'TOKEN=hunter2 make' => 'TOKEN=[masked] make', 'clientSecret: hunter' => 'clientSecret: [masked]',
		'X-Auth-Token: hunter' => 'X-Auth-Token: [masked]', 'run --token hunter' => 'run --token [masked]', 'Authorization: Basic hunter' => 'Authorization: Basic [masked]',
		'https://example.com/hooks/v1/a1b2c3d4e5f6a7b8' => 'https://example.com/hooks/[masked]', 'https://x.webhook.example.com/in/GUID' => 'https://x.webhook.example.com/[masked]',
		'password="correct horse battery" x' => 'password=[masked] x', q{secret: 'two words'} => 'secret: [masked]',
		'{"command":"PASSWORD=\"two words\" make"}' => '{"command":"PASSWORD=[masked] make"}', '{"password": "a b", "c": 1}' => '{"password": [masked], "c": 1}',
	);
	is(mask($_), $masked{$_}, $_) for sort keys %masked;
	is(mask($masked{$_}), $masked{$_}, "a second time: $masked{$_}") for sort keys %masked;
	is(mask($_), $_, "leaves: $_") for ('Cost per token: $5.00, was $8.00', 'cost_per_token: 0.002', 'price of a token: 0.0000005',  'credentials: see the README', 'Basic TypeScript knowledge',
		'if (token === null)', 'The secret: fewer agents', 'https://code.claude.com/docs/en/hooks-guide/setup', 'https://example.com/docs/webhooks/v2/about',
		'apps/web/src/S3Upload/components/Button.tsx', 'apps/web/src/S3Upload/components/Button', 'git show 0e13d17f2c', 'aaaaaaaa/agent-a1b2c3d4e5f6a7b:120', 'the token budget and bearer of news',
		'git@github.com:me/shop.git', 'ssh://git@example.com/shop', 'Basic understanding', 'C:/work/Shop/packages/Core/src/calculations/Prices.ts',
		'/home/me/work/shop2/packages/core/src/calculations/prices', 'https://code.example.com/docs/en/hooks.md', 'compassion: great', '12 passed, tokens: 1200', 'src/components/a-very-long-file-name-of-a-component.test.ts', '1a2b3c4d-0000-1111-2222-333344445555');
};

subtest 'quotes' => sub {
	my $zhe = "\xd0\x96";
	is(quote($zhe x 10, 5), $zhe x 4 . "\xe2\x80\xa6", 'letters are counted, not bytes');
	is(quote("a \n\t b\e[31m!", 20), 'a b!', 'one line without colours');
	is(quote($zhe x 5000, 100), $zhe x 99 . "\xe2\x80\xa6", 'a long text is not cut inside a letter');
	is(quote('x' x 15 . ' ghp_' . 'Ab3dE6gH' x 5, 25), 'x' x 15 . ' [masked]', 'masked before it is cut');
	is(quote(undef, 10), '');
};

subtest 'names' => sub {
	is(name("a\n# b `c` | <d>*"), '`a b c d`', 'on one line, without marks');
	is(length name('x' x 200, 20), 24, 'cut short');
	is(name(undef), '``');
};

subtest 'times' => sub {
	is(epoch('1970-01-02T00:00:01.999Z'), 86401);
	is(epoch('not a time'), undef);
	is(moment('1970-01-02T00:00:01'), 86401, 'local, here UTC');
	is(moment('1970-01-31', 1), 31 * 86400, 'the end of the last day of a month');
	is(moment($_), undef, "not a time: $_") for ('1970-13-01', '01.02.1970', '1970-01-01T5');
};

subtest 'the price list' => sub {
	my $list = decode(read_file("$PLUGIN/prices.json"));
	like($list->{date}, qr/^\d{4}-\d\d-\d\d$/, 'has a date');
	like($list->{source}, qr{^https://}, 'and a source');
	for my $model (sort keys %{ $list->{models} }) {
		my $price = $list->{models}{$model};
		# As the page of the source explains them.
		ok($price->{output} == 5 * $price->{input} && $price->{write_5m} == 1.25 * $price->{input}
			&& $price->{write_1h} == 2 * $price->{input} && $price->{read} > 0 && $price->{read} <= 0.1 * $price->{input}, $model);
	}
};

done_testing();
