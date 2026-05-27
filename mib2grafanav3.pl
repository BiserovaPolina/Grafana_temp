#!/usr/bin/perl

use strict;
use warnings;

use JSON;
use LWP::UserAgent;
use Digest::MD5 qw(md5_hex);
use Getopt::Long;

my %opt = (
    output => 'dashboard.json',
);

GetOptions(
    "url=s"            => \$opt{url},
    "user=s"           => \$opt{user},
    "password=s"       => \$opt{password},
    "template=s"       => \$opt{template},
    "datasource-uid=s" => \$opt{datasource_uid},
    "output=s"         => \$opt{output},
);

die "Missing --url\n"            unless $opt{url};
die "Missing --user\n"           unless $opt{user};
die "Missing --password\n"       unless $opt{password};
die "Missing --template\n"       unless $opt{template};
die "Missing --datasource-uid\n" unless $opt{datasource_uid};

my $ua = LWP::UserAgent->new;
$ua->timeout(30);

sub api_call {
    my ($method, $params, $auth) = @_;

    my $req = {
        jsonrpc => "2.0",
        method  => $method,
        params  => $params,
        id      => 1,
    };

    $req->{auth} = $auth if defined $auth;

    my $res = $ua->post(
        $opt{url},
        'Content-Type' => 'application/json-rpc',
        Content        => encode_json($req),
    );

    die "HTTP ERROR: ".$res->status_line."\n"
        unless $res->is_success;

    my $json = decode_json($res->decoded_content);

    if ($json->{error}) {
        die "API ERROR: ".$json->{error}->{data}."\n";
    }

    return $json->{result};
}

print "[*] Login to Zabbix API\n";

my $auth = api_call(
    "user.login",
    {
        username => $opt{user},
        password => $opt{password},
    }
);

print "[*] Loading template\n";

my $templates = api_call(
    "template.get",
    {
        output => ["templateid","host"],
        filter => {
            host => [ $opt{template} ]
        }
    },
    $auth
);

die "Template not found\n"
    unless @$templates;

my $templateid = $templates->[0]->{templateid};

print "[*] Loading items\n";

my $items = api_call(
    "item.get",
    {
        output => [
            "itemid",
            "name",
            "key_",
            "value_type",
            "valuemapid"
        ],
        templateids => [$templateid],
        webitems => 0,
        inherited => 0,
    },
    $auth
);

print "[*] Loading discovery rules\n";

my $lld = api_call(
    "discoveryrule.get",
    {
        output => [
            "itemid",
            "name",
            "key_"
        ],
        templateids => [$templateid],
    },
    $auth
);

print "[*] Loading item prototypes\n";

my $prototypes = api_call(
    "itemprototype.get",
    {
        output => [
            "itemid",
            "ruleid",
            "name",
            "key_",
            "value_type",
            "valuemapid"
        ],
        discoveryids => [ map { $_->{itemid} } @$lld ]
    },
    $auth
);

print "[*] Loading value maps\n";

my $valuemaps = api_call(
    "valuemap.get",
    {
        output => "extend",
        selectMappings => "extend"
    },
    $auth
);

my %valuemap_lookup;

foreach my $vm (@$valuemaps) {
    $valuemap_lookup{$vm->{valuemapid}} = $vm;
}

sub uid {
    my ($s) = @_;
    return substr(md5_hex($s), 0, 32);
}

my @panels;

my $x = 0;
my $y = 0;

sub next_pos {
    my ($w,$h) = @_;

    my ($cx,$cy) = ($x,$y);

    $x += $w;

    if ($x >= 24) {
        $x = 0;
        $y += $h;
    }

    return ($cx,$cy);
}

print "[*] Building scalar panels\n";

foreach my $item (@$items) {

    next if $item->{key_} =~ /^walk\[/;

    my $panel;

    my $is_text =
        $item->{value_type} == 1 ||
        $item->{value_type} == 2 ||
        $item->{value_type} == 4;

    if ($is_text) {

        my @mappings;

        if ($item->{valuemapid}
            && $valuemap_lookup{$item->{valuemapid}}) {

            foreach my $m (
                @{ $valuemap_lookup{$item->{valuemapid}}->{mappings} }
            ) {
                push @mappings, {
                    type => "value",
                    options => {
                        $m->{value} => {
                            text => $m->{newvalue}
                        }
                    }
                };
            }
        }

        my ($gx,$gy) = next_pos(6,4);

        $panel = {
            type => "stat",
            title => $item->{name},
            id => scalar(@panels)+1,

            datasource => {
                type => "alexanderzobnin-zabbix-datasource",
                uid  => $opt{datasource_uid}
            },

            gridPos => {
                x => $gx,
                y => $gy,
                w => 6,
                h => 4
            },

            options => {
                reduceOptions => {
                    values => JSON::false,
                    calcs => ["lastNotNull"],
                    fields => ""
                },
                orientation => "auto",
                textMode => "value",
                colorMode => "value",
                graphMode => "none",
                justifyMode => "auto"
            },

            fieldConfig => {
                defaults => {
                    mappings => \@mappings
                },
                overrides => []
            },

            targets => [
                {
                    refId => "A",

                    group => {
                        filter => '$group'
                    },

                    host => {
                        filter => '$host'
                    },

                    application => {
                        filter => ''
                    },

                    item => {
                        filter => $item->{name}
                    },

                    functions => [],

                    mode => 0,

                    options => {
                        showDisabledItems => JSON::false,
                        useZabbixValueMapping => JSON::true
                    },

                    resultFormat => "table",

                    datasource => {
                        type => "alexanderzobnin-zabbix-datasource",
                        uid  => $opt{datasource_uid}
                    }
                }
            ]
        };

    } else {

        my ($gx,$gy) = next_pos(12,8);

        $panel = {
            type => "timeseries",
            title => $item->{name},
            id => scalar(@panels)+1,

            datasource => {
                type => "alexanderzobnin-zabbix-datasource",
                uid  => $opt{datasource_uid}
            },

            gridPos => {
                x => $gx,
                y => $gy,
                w => 12,
                h => 8
            },

            targets => [
                {
                    refId => "A",

                    group => {
                        filter => '$group'
                    },

                    host => {
                        filter => '$host'
                    },

                    application => {
                        filter => ''
                    },

                    item => {
                        filter => $item->{name}
                    },

                    functions => [],

                    mode => 0,

                    options => {
                        showDisabledItems => JSON::false
                    },

                    resultFormat => "time_series",

                    datasource => {
                        type => "alexanderzobnin-zabbix-datasource",
                        uid  => $opt{datasource_uid}
                    }
                }
            ],

            options => {
                legend => {
                    displayMode => "list",
                    placement => "bottom"
                },
                tooltip => {
                    mode => "single"
                }
            }
        };
    }

    push @panels, $panel;
}

print "[*] Building LLD table panels\n";

foreach my $rule (@$lld) {

    my @rule_items =
        grep {
            $_->{ruleid}
            && $_->{ruleid} eq $rule->{itemid}
        } @$prototypes;

    next unless @rule_items;

    my ($gx,$gy) = next_pos(24,10);

    my @targets;

    my $ref = 'A';

    foreach my $p (@rule_items) {

        push @targets, {

            refId => $ref++,

            group => {
                filter => '$group'
            },

            host => {
                filter => '$host'
            },

            item => {
                filter => $p->{name}
            },

            functions => [],

            mode => 0,

            options => {
                showDisabledItems => JSON::false,
                useZabbixValueMapping => JSON::true
            },

            resultFormat => "table",

            datasource => {
                type => "alexanderzobnin-zabbix-datasource",
                uid  => $opt{datasource_uid}
            }
        };
    }

    push @panels, {

        type => "table",

        title => $rule->{name},

        id => scalar(@panels)+1,

        datasource => {
            type => "alexanderzobnin-zabbix-datasource",
            uid  => $opt{datasource_uid}
        },

        gridPos => {
            x => $gx,
            y => $gy,
            w => 24,
            h => 10
        },

        targets => \@targets,

        transformations => [

            {
                id => "merge",
                options => {}
            },

            {
                id => "organize",
                options => {}
            }

        ],

        options => {
            showHeader => JSON::true
        }
    };
}

print "[*] Building dashboard\n";

my $dashboard = {

    id => undef,

    uid => uid($opt{template}),

    title => $opt{template},

    timezone => "browser",

    schemaVersion => 38,

    version => 1,

    editable => JSON::true,

    templating => {

        list => [

            {
                name => "group",

                label => "Group",

                type => "query",

                datasource => {
                    type => "alexanderzobnin-zabbix-datasource",
                    uid  => $opt{datasource_uid}
                },

                query => "groups()",

                refresh => 1,

                multi => JSON::false,

                includeAll => JSON::false,

                current => {
                    selected => JSON::false
                }
            },

            {
                name => "host",

                label => "Host",

                type => "query",

                datasource => {
                    type => "alexanderzobnin-zabbix-datasource",
                    uid  => $opt{datasource_uid}
                },

                query => 'hosts(group="$group")',

                refresh => 1,

                multi => JSON::false,

                includeAll => JSON::false,

                current => {
                    selected => JSON::false
                }
            }

        ]
    },

    panels => \@panels,

    time => {
        from => "now-24h",
        to   => "now"
    },

    refresh => "30s"
};

open(my $fh, ">", $opt{output})
    or die "Cannot open output file\n";

print $fh to_json($dashboard, {
    pretty => 1
});

close($fh);

print "\n";
print "Dashboard saved to: $opt{output}\n";
print "\n";
print "Import JSON into Grafana.\n";
print "\n";
