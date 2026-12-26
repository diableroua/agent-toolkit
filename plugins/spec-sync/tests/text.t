use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/lib";
use Test::More;
use Sandbox;
use SpecSync::Json qw(encode decode);
use SpecSync::Text qw(mask cut moment epoch);

# The full tests of masking and JSON are in agent-retro, where they come from.

is_deeply(decode('{"a":[1,-2.5,true,null],"b":"\u0416\n\ud83d\ude00"}'), { a => [1, -2.5, 1, undef], b => "\xd0\x96\n\xf0\x9f\x98\x80" }, 'JSON is read');
ok(!eval { decode($_); 1 }, "refuses $_") for '{"a":1', '[1,]', '"open', 'nul';
is_deeply(decode(encode({ t => "a\"\\\n\x01" })), { t => "a\"\\\n\x01" }, 'and written');

my $random = 'Ab3dE6gH' x 5;
like(mask("before $_ after"), qr/^before .*\[masked\] after$/, substr $_, 0, 10) for "ghp_$random", "sk-ant-$random", 'AKIA' . 'ABCDEFGH12345678', 'password: hunter2';
is(mask($_), $_, "leaves: $_") for 'the token budget', 'apps/web/src/components/Button.tsx', 'R4: 12 passed', 'commit 0e13d17f2c';
is(mask("x\n-----BEGIN RSA PRIVATE KEY-----\nabc\n-----END RSA PRIVATE KEY-----\ny"), "x\n[masked]\ny");

is_deeply([cut("\xd0\x96" x 5, 3)], ["\xd0\x96" x 3, 2], 'letters are counted, not bytes');
is_deeply([cut('abc', 3)], ['abc', 0]);
is(moment('2026-03-10'), 1773100800);
is(moment('2026-13-10'), undef);
is(epoch('2026-03-10T00:00:01.500Z'), 1773100801);

done_testing();
