#!/usr/bin/perl

use strict;
use warnings;
use JSON::PP;
use XML::Simple;
use Getopt::Long;
use Digest::MD5 qw(md5_hex);

my $input;
my $output = 'dashboard.json';
my $title  = 'HSM Dashboard';

GetOptions(
    'input=s'  => \$input,
    'output=s' => \$output,
    'title=s'  => \$title,
);

if (!$input) {
    die "Usage: perl zbx2grafana.pl --input template.json|template.xml [--output dashboard.json]\n";
}

my $template = load_template($input);

my @panels;
my $panel_id = 1;
my $y = 0;

foreach my $item (@{$template->{items}}) {

    next if is_trap($item);

    my $panel;

    if (is_table($item)) {
        $panel = build_table_panel($item, $panel_id++, $y);
        $y += 10;
    }
    elsif (is_numeric($item)) {
        $panel = build_graph_panel($item, $panel_id++, $y);
        $y += 8;
    }
    else {
        $panel = build_text_panel($item, $panel_id++, $y);
        $y += 5;
    }

    push @panels, $panel if $panel;
}

my $dashboard = {
    annotations => {
        list => []
    },
    editable => JSON::PP::true,
    fiscalYearStartMonth => 0,
    graphTooltip => 0,
    links => [],
    liveNow => JSON::PP::false,
    panels => \@panels,
    refresh => '30s',
    schemaVersion => 38,
    style => 'dark',
    tags => ['snmp','zabbix','hsm'],
    templating => {
        list => [
            {
                name => 'group',
                type => 'query',
                datasource => {
                    type => 'alexanderzobnin-zabbix-datasource',
                    uid  => '${DS_ZABBIX}'
                },
                query => 'groups',
                refresh => 1,
                includeAll => JSON::PP::false,
                multi => JSON::PP::false,
            },
            {
                name => 'host',
                type => 'query',
                datasource => {
                    type => 'alexanderzobnin-zabbix-datasource',
                    uid  => '${DS_ZABBIX}'
                },
                query => 'hosts',
                hostFilter => '/$group/',
                refresh => 1,
                includeAll => JSON::PP::false,
                multi => JSON::PP::false,
            }
        ]
    },
    time => {
        from => 'now-24h',
        to   => 'now'
    },
    timezone => '',
    title => $title,
    uid => substr(md5_hex($title), 0, 12),
    version => 1,
};

open(my $fh, '>', $output) or die "Cannot write $output: $!";
print $fh JSON::PP->new->pretty->canonical->encode({ dashboard => $dashboard, overwrite => JSON::PP::true });
close($fh);

print "Dashboard generated: $output\n";

sub load_template {
    my ($file) = @_;

    if ($file =~ /\.json$/i) {
        open(my $fh, '<', $file) or die $!;
        local $/;
        my $json = <$fh>;
        close($fh);

        my $data = decode_json($json);

        my @items;

        if (exists $data->{zabbix_export}) {
            foreach my $tpl (@{$data->{zabbix_export}->{templates}}) {

                if ($tpl->{items}) {
                    push @items, @{$tpl->{items}};
                }

                if ($tpl->{discovery_rules}) {
                    foreach my $rule (@{$tpl->{discovery_rules}}) {
                        if ($rule->{item_prototypes}) {
                            foreach my $proto (@{$rule->{item_prototypes}}) {
                                $proto->{is_table} = 1;
                                push @items, $proto;
                            }
                        }
                    }
                }
            }
        }

        return { items => \@items };
    }
    elsif ($file =~ /\.xml$/i) {

        my $xml = XML::Simple->new(ForceArray => 1, KeyAttr => []);
        my $data = $xml->XMLin($file);

        my @items;

        foreach my $tpl (@{$data->{templates}->[0]->{template}}) {

            if ($tpl->{items}) {
                push @items, @{$tpl->{items}->[0]->{item}};
            }

            if ($tpl->{discovery_rules}) {
                foreach my $rule (@{$tpl->{discovery_rules}->[0]->{discovery_rule}}) {
                    if ($rule->{item_prototypes}) {
                        foreach my $proto (@{$rule->{item_prototypes}->[0]->{item_prototype}}) {
                            $proto->{is_table} = 1;
                            push @items, $proto;
                        }
                    }
                }
            }
        }

        return { items => \@items };
    }

    die "Unsupported file format\n";
}

sub is_numeric {
    my ($item) = @_;

    my $vt = get_value($item, 'value_type');

    return 1 if defined $vt && ($vt eq '0' || $vt eq '3');

    return 0;
}

sub is_table {
    my ($item) = @_;
    return $item->{is_table} ? 1 : 0;
}

sub is_trap {
    my ($item) = @_;

    my $type = get_value($item, 'type');

    return 1 if defined $type && $type eq '17';

    return 0;
}

sub build_graph_panel {
    my ($item, $id, $y) = @_;

    my $name = get_name($item);
    my $key  = get_key($item);

    return {
        datasource => {
            type => 'alexanderzobnin-zabbix-datasource',
            uid  => '${DS_ZABBIX}'
        },
        fieldConfig => {
            defaults => {
                color => {
                    mode => 'palette-classic'
                },
                thresholds => {
                    mode => 'absolute',
                    steps => [
                        { color => 'green', value => undef },
                        { color => 'red', value => 80 }
                    ]
                }
            },
            overrides => []
        },
        gridPos => {
            h => 8,
            w => 12,
            x => 0,
            y => $y
        },
        id => $id,
        options => {
            legend => {
                displayMode => 'list',
                placement => 'bottom'
            }
        },
        targets => [
            {
                datasource => {
                    type => 'alexanderzobnin-zabbix-datasource',
                    uid  => '${DS_ZABBIX}'
                },
                group => {
                    filter => '$group'
                },
                host => {
                    filter => '$host'
                },
                item => {
                    filter => $key
                },
                mode => 0,
                functions => [],
                resultFormat => 'time_series',
                refId => 'A'
            }
        ],
        title => $name,
        type => 'timeseries'
    };
}

sub build_text_panel {
    my ($item, $id, $y) = @_;

    my $name = get_name($item);
    my $key  = get_key($item);

    return {
        datasource => {
            type => 'alexanderzobnin-zabbix-datasource',
            uid  => '${DS_ZABBIX}'
        },
        fieldConfig => {
            defaults => {
                mappings => [],
                thresholds => {
                    mode => 'absolute',
                    steps => [
                        { color => 'green', value => undef }
                    ]
                }
            },
            overrides => []
        },
        gridPos => {
            h => 5,
            w => 6,
            x => 0,
            y => $y
        },
        id => $id,
        options => {
            colorMode => 'value',
            graphMode => 'none',
            justifyMode => 'center',
            orientation => 'auto',
            reduceOptions => {
                calcs => ['lastNotNull'],
                fields => '',
                values => JSON::PP::false
            },
            textMode => 'value'
        },
        targets => [
            {
                datasource => {
                    type => 'alexanderzobnin-zabbix-datasource',
                    uid  => '${DS_ZABBIX}'
                },
                group => {
                    filter => '$group'
                },
                host => {
                    filter => '$host'
                },
                item => {
                    filter => $key
                },
                mode => 0,
                resultFormat => 'table',
                refId => 'A'
            }
        ],
        title => $name,
        type => 'stat'
    };
}

sub build_table_panel {
    my ($item, $id, $y) = @_;

    my $name = get_name($item);
    my $key  = get_key($item);

    return {
        datasource => {
            type => 'alexanderzobnin-zabbix-datasource',
            uid  => '${DS_ZABBIX}'
        },
        fieldConfig => {
            defaults => {},
            overrides => []
        },
        gridPos => {
            h => 10,
            w => 24,
            x => 0,
            y => $y
        },
        id => $id,
        options => {
            footer => {
                enablePagination => JSON::PP::true,
                show => JSON::PP::false
            },
            showHeader => JSON::PP::true
        },
        targets => [
            {
                datasource => {
                    type => 'alexanderzobnin-zabbix-datasource',
                    uid  => '${DS_ZABBIX}'
                },
                group => {
                    filter => '$group'
                },
                host => {
                    filter => '$host'
                },
                item => {
                    filter => $key
                },
                mode => 0,
                resultFormat => 'table',
                refId => 'A'
            }
        ],
        title => "$name Table",
        type => 'table'
    };
}

sub get_name {
    my ($item) = @_;

    return get_value($item, 'name') || 'Unknown';
}

sub get_key {
    my ($item) = @_;

    return get_value($item, 'key')
        || get_value($item, 'key_')
        || 'unknown';
}

sub get_value {
    my ($hash, $key) = @_;

    return undef unless exists $hash->{$key};

    if (ref($hash->{$key}) eq 'ARRAY') {
        return $hash->{$key}->[0];
    }

    return $hash->{$key};
}
