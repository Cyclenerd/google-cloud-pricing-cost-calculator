#!/usr/bin/env perl

#
# Copy (or delete) the pricing of selected machine types into the released
# pricing file without touching any other price. Use this when build/skus.db is
# older than the released pricing.yml, so a full copy would roll back prices.
#
# Usage (from the repository root, after `cd build && perl pricing.pl`):
#   perl .agents/skills/add-machine-type/scripts/splice-pricing.pl m4-hypermem-2 m4n-hypermem-2
#   perl .agents/skills/add-machine-type/scripts/splice-pricing.pl --delete old-machine-1
#   perl .agents/skills/add-machine-type/scripts/splice-pricing.pl --from build/pricing.yml --to pricing.yml ...
#
# Splices compute.instance.<machine> and compute.license.<machine>.
#

use strict;
use warnings;
use Getopt::Long;
use YAML::XS qw(LoadFile Dump);

my $from   = 'build/pricing.yml';
my $to     = 'pricing.yml';
my $delete = 0;
GetOptions('from=s' => \$from, 'to=s' => \$to, 'delete' => \$delete)
	or die "Usage: $0 [--from FILE] [--to FILE] [--delete] machine-type...\n";
die "Usage: $0 [--from FILE] [--to FILE] [--delete] machine-type...\n" unless @ARGV;

my $target = LoadFile($to);
my $source = $delete ? undef : LoadFile($from);
my $errors = 0;

foreach my $machine (@ARGV) {
	foreach my $section ('instance', 'license') {
		if ($delete) {
			if (delete $target->{'compute'}->{$section}->{$machine}) {
				print "DELETED: compute.$section.$machine\n";
			}
			next;
		}
		my $entry = $source->{'compute'}->{$section}->{$machine};
		unless ($entry) {
			warn "ERROR: compute.$section.$machine not found in '$from'\n";
			$errors++;
			next;
		}
		if ($section eq 'instance') {
			my @regions = sort grep { exists $entry->{'cost'}->{$_}->{'month'} } keys %{ $entry->{'cost'} || {} };
			if (@regions) {
				printf "COPIED: compute.instance.%s (%d regions with on-demand price: %s)\n", $machine, scalar(@regions), join(' ', @regions);
			} else {
				warn "WARNING: compute.instance.$machine has no on-demand price in any region (missing SKUs/mapping?)\n";
			}
		} else {
			print "COPIED: compute.license.$machine\n";
		}
		$target->{'compute'}->{$section}->{$machine} = $entry;
	}
}
die "Nothing written: $errors error(s)\n" if $errors;

open my $fh, '>', $to or die "ERROR: Cannot write '$to': $!\n";
print $fh Dump($target);
close $fh;
print "WRITTEN: $to\n";
