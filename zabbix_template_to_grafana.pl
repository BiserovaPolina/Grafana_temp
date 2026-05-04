#!/usr/bin/env perl

=pod

=head1 NAME

zabbix_template_to_grafana.pl - Generate Grafana dashboard JSON from Zabbix template items

=head1 SYNOPSIS

  perl zabbix_template_to_grafana.pl \
    --zabbix-url https://zabbix.example/api_jsonrpc.php \
    --user Admin \
    --password 'zabbix' \
    --template 'Template SNMP MY-MIB' \
    --output grafana-dashboard.json

Minimal, if you want the script to find the first matching SNMP/MIB template:

  perl zabbix_template_to_grafana.pl \
    --zabbix-url http://127.0.0.1/zabbix/api_jsonrpc.php \
    --user Admin \
    --password 'zabbix' \
    --output grafana-dashboard.json

=head1 DESCRIPTION

This script creates an importable Grafana dashboard JSON for the Grafana-Zabbix
plugin datasource. It reads numeric items and numeric item prototypes from a
Zabbix template via Zabbix API and creates Time series panels.

Designed for Grafana 10/11/12 style dashboards and the alexanderzobnin Zabbix
plugin. During import Grafana will ask you to select the Zabbix datasource.

=cut

use strict;
use warnings;
use utf8;
use Getopt::Long qw(GetOptions);
use Pod::Usage qw(pod2usage);
use JSON::PP qw(encode_json decode_json);
use LWP::UserAgent;
use HTTP::Request;
use URI::Escape qw(uri_escape_utf8);
use POSIX qw(ceil);

binmode STDOUT, ':encoding(UTF-8)';
binmode STDERR, ':encoding(UTF-8)';

my %opts = (
    datasource_name => 'zabbix',
    datasource_uid  => '${DS_ZABBIX}',
    dashboard_title => 'Zabbix SNMP MIB Graphs',
    output          => '-',
    max_panels      => 200,
    panel_width     => 12,
    panel_height    => 8,
    group_filter    => '/.*/',
    host_filter     => '$host',
    template        => '',
    timeout         => 30,
    help            => 0,
);

GetOptions(
    'zabbix-url=s'       => \$opts{zabbix_url},
    'user=s'             => \$opts{user},
    'password=s'         => \$opts{password},
    'token=s'            => \$opts{token},
    'template=s'         => \$opts{template},
    'datasource=s'       => \$opts{datasource_name},
    'datasource-uid=s'   => \$opts{datasource_uid},
    'dashboard-title=s'  => \$opts{dashboard_title},
    'output=s'           => \$opts{output},
    'max-panels=i'       => \$opts{max_panels},
    'group-filter=s'     => \$opts{group_filter},
    'host-filter=s'      => \$opts{host_filter},
    'timeout=i'          => \$opts{timeout},
    'help|h'             => \$opts{help},
) or pod2usage(2);

pod2usage(0) if $opts{help};

for my $required (qw/zabbix_url/) {
    die "Missing --$required\n" unless $opts{$required};
}

if (!$opts{token} && (!$opts{user} || !$opts{password})) {
    die "Use either --token or both --user and --password\n";
}

my $ua = LWP::UserAgent->new(timeout => $opts{timeout});
$ua->agent('zabbix-template-to-grafana/1.0');

my $rpc_id = 1;
my $auth = $opts{token};

sub json_rpc {
    my ($method, $params, $use_auth) = @_;
    $use_auth = 1 unless defined $use_auth;

    my $payload = {
        jsonrpc => '2.0',
        method  => $method,
        params  => $params || {},
        id      => $rpc_id++,
    };
    $payload->{auth} = $auth if $use_auth && defined $auth && length $auth;

    my $req = HTTP::Request->new(POST => $opts{zabbix_url});
    $req->header('Content-Type' => 'application/json-rpc');
    $req->content(encode_json($payload));

    my $res = $ua->request($req);
    die "HTTP error from Zabbix API: " . $res->status_line . "\n" unless $res->is_success;

    my $data = decode_json($res->decoded_content);
    if ($data->{error}) {
        die "Zabbix API error in $method: $data->{error}->{message}; $data->{error}->{data}\n";
    }
    return $data->{result};
}

if (!$auth) {
    $auth = json_rpc('user.login', {
        username => $opts{user},
        password => $opts{password},
    }, 0);
}

sub find_template {
    my ($name) = @_;

    my $params = {
        output => ['templateid', 'host', 'name'],
        sortfield => 'name',
    };

    if ($name) {
        $params->{filter} = { host => [$name], name => [$name] };
    } else {
        $params->{search} = { host => 'SNMP', name => 'SNMP' };
        $params->{searchByAny} = JSON::PP::true;
    }

    my $templates = json_rpc('template.get', $params);

    if (!$name && (!@$templates)) {
        $templates = json_rpc('template.get', {
            output => ['templateid', 'host', 'name'],
            sortfield => 'name',
            limit => 1,
        });
    }

    die "Template not found. Specify --template exactly as shown in Zabbix.\n" unless @$templates;
    return $templates->[0];
}

my $template = find_template($opts{template});
my $templateid = $template->{templateid};

sub get_numeric_items {
    my ($templateid) = @_;

    # Zabbix value_type: 0 = numeric float, 3 = numeric unsigned.
    my @numeric_types = ('0', '3');

    my $items = json_rpc('item.get', {
        output => ['itemid', 'name', 'key_', 'value_type', 'units', 'type', 'status', 'flags'],
        templateids => [$templateid],
        filter => { value_type => \@numeric_types },
        sortfield => 'name',
    });

    my $protos = json_rpc('itemprototype.get', {
        output => ['itemid', 'itemprototypeid', 'name', 'key_', 'value_type', 'units', 'type', 'status'],
        templateids => [$templateid],
        filter => { value_type => \@numeric_types },
        sortfield => 'name',
    });

    my @all;
    for my $it (@$items) {
        next if $it->{key_} =~ /\.walk$/i;
        next if $it->{name} =~ /SNMP walk/i;
        push @all, { %$it, kind => 'item' };
    }
    for my $it (@$protos) {
        next if $it->{key_} =~ /\.walk$/i;
        push @all, { %$it, kind => 'prototype' };
    }

    return \@all;
}

sub regex_quote_name {
    my ($s) = @_;
    $s = '' unless defined $s;
    $s =~ s/\{#(?:[A-Z0-9_]+)\}/.*/g;       # LLD macro becomes wildcard
    $s =~ s/([\^\$\(\)\[\]\+\?\|\\])/\\$1/g;
    return '/' . $s . '/';
}

sub safe_uid {
    my ($s) = @_;
    $s = lc($s || 'zabbix-mib-graphs');
    $s =~ s/[^a-z0-9_-]+/-/g;
    $s =~ s/^-+|-+$//g;
    $s = substr($s, 0, 40);
    return $s || 'zabbix-mib-graphs';
}

sub zabbix_target {
    my ($item_name, $ref_id) = @_;
    return {
        schema => 12,
        queryType => '0',
        group => { filter => $opts{group_filter} },
        host => { filter => $opts{host_filter} },
        application => { filter => '' },
        itemTag => { filter => '' },
        item => { filter => regex_quote_name($item_name) },
        macro => { filter => '' },
        functions => [],
        trigger => { filter => '' },
        countTriggersBy => '',
        tags => { filter => '' },
        proxy => { filter => '' },
        textFilter => '',
        evaltype => '0',
        options => {
            showDisabledItems => JSON::PP::false,
            skipEmptyValues => JSON::PP::false,
            disableDataAlignment => JSON::PP::false,
            useZabbixValueMapping => JSON::PP::false,
            useTrends => 'default',
            count => JSON::PP::false,
        },
        table => { skipEmptyValues => JSON::PP::false },
        datasource => {
            type => 'alexanderzobnin-zabbix-datasource',
            uid => $opts{datasource_uid},
        },
        refId => $ref_id || 'A',
        resultFormat => 'time_series',
    };
}

sub grafana_unit {
    my ($units) = @_;
    return 'short' unless defined $units && length $units;
    return 's'        if $units eq 's' || $units =~ /sec|second/i;
    return 'bytes'    if $units eq 'B' || $units =~ /bytes?|octets?/i;
    return 'bps'      if $units =~ /^b(?:ps)?$/i || $units =~ /bits per second/i;
    return 'percent'  if $units eq '%' || $units =~ /percent/i;
    return 'short';
}

sub make_panel {
    my ($item, $id, $x, $y, $w, $h) = @_;
    my $title = $item->{name};
    $title =~ s/\s+for\s+\{#SNMP(?:INDEX|VALUE)\}//i;

    return {
        id => $id,
        title => $title,
        type => 'timeseries',
        datasource => {
            type => 'alexanderzobnin-zabbix-datasource',
            uid => $opts{datasource_uid},
        },
        gridPos => { h => $h, w => $w, x => $x, y => $y },
        fieldConfig => {
            defaults => {
                unit => grafana_unit($item->{units}),
                custom => {
                    drawStyle => 'line',
                    lineInterpolation => 'linear',
                    barAlignment => 0,
                    lineWidth => 1,
                    fillOpacity => 10,
                    gradientMode => 'none',
                    spanNulls => JSON::PP::false,
                    showPoints => 'never',
                    pointSize => 5,
                    stacking => { mode => 'none', group => 'A' },
                    axisPlacement => 'auto',
                    axisLabel => '',
                    scaleDistribution => { type => 'linear' },
                    hideFrom => { tooltip => JSON::PP::false, viz => JSON::PP::false, legend => JSON::PP::false },
                    thresholdsStyle => { mode => 'off' },
                },
                color => { mode => 'palette-classic' },
                mappings => [],
                thresholds => { mode => 'absolute', steps => [ { color => 'green', value => undef }, { color => 'red', value => 80 } ] },
            },
            overrides => [],
        },
        options => {
            tooltip => { mode => 'multi', sort => 'none' },
            legend => { showLegend => JSON::PP::true, displayMode => 'list', placement => 'bottom', calcs => ['lastNotNull', 'mean', 'max'] },
        },
        targets => [ zabbix_target($item->{name}, 'A') ],
    };
}

my $items = get_numeric_items($templateid);
@$items = @$items[0 .. $opts{max_panels}-1] if @$items > $opts{max_panels};

die "No numeric items or item prototypes found in template '$template->{name}'.\n" unless @$items;

my @panels;
my $id = 1;
my $w = $opts{panel_width};
my $h = $opts{panel_height};
my $cols = int(24 / $w) || 1;
for my $i (0 .. $#$items) {
    my $col = $i % $cols;
    my $row = int($i / $cols);
    push @panels, make_panel($items->[$i], $id++, $col * $w, $row * $h, $w, $h);
}

my $dashboard = {
    __inputs => [
        {
            name => 'DS_ZABBIX',
            label => $opts{datasource_name},
            description => 'Grafana-Zabbix datasource',
            type => 'datasource',
            pluginId => 'alexanderzobnin-zabbix-datasource',
            pluginName => 'Zabbix',
        }
    ],
    __requires => [
        { type => 'grafana', id => 'grafana', name => 'Grafana', version => '10.0.0' },
        { type => 'datasource', id => 'alexanderzobnin-zabbix-datasource', name => 'Zabbix', version => '4.0.0' },
        { type => 'panel', id => 'timeseries', name => 'Time series', version => '' },
    ],
    annotations => { list => [] },
    editable => JSON::PP::true,
    fiscalYearStartMonth => 0,
    graphTooltip => 1,
    id => undef,
    uid => safe_uid($opts{dashboard_title}),
    title => $opts{dashboard_title} . ' - ' . ($template->{name} || $template->{host}),
    tags => ['zabbix', 'snmp', 'mib', 'generated'],
    timezone => 'browser',
    schemaVersion => 39,
    version => 1,
    refresh => '1m',
    time => { from => 'now-6h', to => 'now' },
    templating => {
        list => [
            {
                name => 'host',
                label => 'Host',
                type => 'query',
                datasource => { type => 'alexanderzobnin-zabbix-datasource', uid => $opts{datasource_uid} },
                refresh => 1,
                query => {
                    queryType => 'host',
                    group => $opts{group_filter},
                    host => '/.*/',
                },
                regex => '',
                sort => 1,
                multi => JSON::PP::false,
                includeAll => JSON::PP::false,
                current => {},
            }
        ]
    },
    panels => \@panels,
};

my $json = JSON::PP->new->utf8->pretty->canonical->encode($dashboard);

if ($opts{output} eq '-' || !$opts{output}) {
    print $json;
} else {
    open my $fh, '>:encoding(UTF-8)', $opts{output} or die "Cannot write $opts{output}: $!\n";
    print {$fh} $json;
    close $fh;
    print STDERR "Written $opts{output}. Template: $template->{name}. Panels: " . scalar(@panels) . "\n";
}

END {
    if ($auth && !$opts{token}) {
        eval { json_rpc('user.logout', [], 1); };
    }
}
