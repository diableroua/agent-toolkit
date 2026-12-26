package AgentRetro::Prices;

# List prices, from prices.json. A model or a mode that is not in the file has
# no price: undef, never zero.

use strict;
use warnings;
use Exporter 'import';
use File::Basename qw(dirname);
use AgentRetro::Project qw(load);

our @EXPORT_OK = qw(cost rate write_rate);
our $LIST = load(dirname(__FILE__) . '/../../prices.json');

# "us.anthropic.claude-x-1-20250101-v1:0" and "claude-x-1[1m]" are claude-x-1.
sub entry {
	my ($model) = @_;
	my ($name) = $model =~ /(claude-[a-z]+(?:-\d{1,2})+)(?!\d)/ or return undef;
	return $LIST->{models}{$name};
}

# Dollars for one token of a kind in a reply.
sub rate {
	my ($reply, $kind) = @_;
	my $entry = entry($reply->{model}) or return undef;
	my $rate = $entry->{$kind} / 1e6;
	if ($reply->{fast}) { $rate *= $entry->{fast} // return undef }
	$rate *= $LIST->{us} if $reply->{us};
	my $tokens = $reply->{tokens};
	$rate *= $entry->{over}{factor} if $entry->{over}
		&& $tokens->{input} + $tokens->{read} + $tokens->{write_5m} + $tokens->{write_1h} > $entry->{over}{tokens};
	return $rate;
}

# The kind of cache a reply writes to decides what a written token costs.
sub write_rate {
	my ($reply) = @_;
	return rate($reply, $reply->{tokens}{write_1h} ? 'write_1h' : 'write_5m');
}

sub cost {
	my ($reply) = @_;
	my $sum = 0;
	for my $kind (keys %{ $reply->{tokens} }) {
		$sum += $reply->{tokens}{$kind} * (rate($reply, $kind) // return undef);
	}
	return $sum;
}

1;
