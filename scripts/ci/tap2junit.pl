#!/usr/bin/env perl
# tap2junit.pl <report.xml> <test file>... — runs TAP test files with Perl's core TAP::Parser and writes ONE JUnit
# report: a <testsuite> per file, a <testcase> per TAP test (B268: the long tail's integration tier needs a report for
# Trunk, and TAP::Formatter::JUnit is not a dependency the lab carries; core Perl is enough).
#
# Fail closed: exit 1 when any test fails, and when a file verified nothing (no tests, a plan it did not meet, a
# non-zero exit or a parse error), naming the file; exit 2 for usage. A file runs as `perl -Ilib <file>` from the
# current directory, as `prove -l` runs it, unless TAP_EXEC names another interpreter and its arguments (Lua: `resty -I
# lua`), split on spaces.
# Tests: scripts/tests/tap2junit.bats.
use strict;
use warnings;
use TAP::Parser;

my ($report, @files) = @ARGV;
if (!defined $report || !@files) {
    print STDERR "usage: tap2junit.pl <report.xml> <test file>...\n";
    exit 2;
}

sub xml { my $s = shift // ''; $s =~ s/&/&amp;/g; $s =~ s/</&lt;/g; $s =~ s/>/&gt;/g; $s =~ s/"/&quot;/g; $s }

my ($bad, @suites) = (0);
for my $file (@files) {
    my @exec = length($ENV{TAP_EXEC} // '') ? split(' ', $ENV{TAP_EXEC}) : ($^X, '-Ilib');
    my $parser = TAP::Parser->new({exec => [@exec, $file], merge => 1});
    my (@cases, $failures);
    while (my $result = $parser->next) {
        print $result->as_string, "\n";
        next unless $result->is_test;
        my $name = $result->description // '';
        $name =~ s/\A\s*-\s*//;
        $name = 'test ' . $result->number unless length $name;
        if ($result->is_ok) {
            push @cases, sprintf '    <testcase classname="%s" name="%s"/>', xml($file =~ s{.*/}{}r), xml($name);
        }
        else {
            $failures++;
            push @cases, sprintf '    <testcase classname="%s" name="%s"><failure message="%s"/></testcase>',
                xml($file =~ s{.*/}{}r), xml($name), xml($result->as_string);
        }
    }
    my $short = $file =~ s{.*/}{}r;
    my @why;
    push @why, 'no tests ran'                                  unless $parser->tests_run;
    push @why, 'the plan was not met'                          if $parser->tests_run && !$parser->is_good_plan;
    push @why, 'it exited ' . ($parser->exit // '?')           if $parser->exit;
    push @why, 'TAP parse errors: ' . join('; ', $parser->parse_errors) if $parser->parse_errors;
    if (@why) {
        print STDERR "tap2junit: $file verified nothing reliable: " . join(', ', @why) . "\n";
        $bad = 1;
        push @cases, sprintf '    <testcase classname="%s" name="the file"><error message="%s"/></testcase>',
            xml($short), xml(join ', ', @why);
    }
    $bad = 1 if $failures;
    push @suites, sprintf(qq(  <testsuite name="%s" tests="%d" failures="%d">\n%s\n  </testsuite>),
        xml($short), scalar(@cases), $failures // 0, join("\n", @cases));
}

open my $out, '>', $report or die "tap2junit: cannot write $report: $!\n";
print $out qq(<?xml version="1.0" encoding="UTF-8"?>\n<testsuites>\n), join("\n", @suites), "\n</testsuites>\n";
close $out;
exit($bad ? 1 : 0);
