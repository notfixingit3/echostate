package db

import (
	"context"
	"fmt"
	"os"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/notfixingit3/echostate/internal/models"
)

func TestNeo4jLiveSyncAndGraphViews(t *testing.T) {
	uri := os.Getenv("NEO4J_URI")
	if uri == "" {
		uri = "bolt://localhost:7687"
	}
	user := os.Getenv("NEO4J_USER")
	if user == "" {
		user = "neo4j"
	}
	pass := os.Getenv("NEO4J_PASSWORD")

	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()

	client, err := NewNeo4jClient(uri, user, pass)
	if err != nil {
		t.Fatalf("NewNeo4jClient: %v", err)
	}
	defer client.Close(context.Background())

	pingCtx, pingCancel := context.WithTimeout(ctx, 5*time.Second)
	err = client.driver.VerifyConnectivity(pingCtx)
	pingCancel()
	if err != nil {
		if os.Getenv("ECHOSTATE_REQUIRE_NEO4J") == "1" {
			t.Fatalf("neo4j required but unreachable at %s: %v", uri, err)
		}
		t.Skipf("neo4j not available: %v", err)
	}

	suffix := uuid.NewString()[:8]
	hostA := "live-a-" + suffix + ".example.com"
	hostB := "live-b-" + suffix + ".example.com"
	sharedHopIP := fmt.Sprintf("198.51.100.%d", 100+int(suffix[0])%100)

	mkTarget := func(host string) *models.Target {
		return &models.Target{
			ID:        uuid.New(),
			Host:      host,
			CreatedAt: time.Now().Add(-time.Hour),
		}
	}
	targetA := mkTarget(hostA)
	targetB := mkTarget(hostB)

	rawFor := func(host string, hop2 string) map[string]any {
		return map[string]any{
			"asn": map[string]any{
				"asn":    "15169",
				"ip":     "93.184.216.34",
				"prefix": "93.184.216.0/24",
				"routing": map[string]any{
					"hijack_risk":     "low",
					"visible_origins": []any{"15169", "64500"},
					"as_paths":        []any{"64500 15169"},
					"rpki": map[string]any{
						"validating_roas": []any{
							map[string]any{"origin": "15169", "validity": "valid"},
						},
					},
				},
				"peeringdb": map[string]any{
					"ixlan": []any{
						map[string]any{"ix_id": 1, "ix_name": "Equinix Ashburn", "country": "US", "city": "Ashburn", "speed": 10000},
					},
				},
			},
			"tls": map[string]any{
				"jarm":      "27d40d40d29d40d1dc28d1d000a1d0a1d2d2d0002d1d2d2d2d2d2d2d2d2d2d2d2",
				"ja3s":      "f4fe1c9b2d1e8a7c6b5d4e3f2a1b0c9d",
				"issuer":    "Let's Encrypt",
				"dns_names": []any{hostA, "shared-" + suffix + ".example.com"},
			},
			"favicon": map[string]any{"mmh3": "-123456789"},
			"ct": map[string]any{
				"subdomains": []any{hostB, "www." + hostA},
			},
			"dns": map[string]any{
				"NS":    []any{"ns1.example.com.", "ns2.example.com."},
				"MX":    []any{"10 mail.example.com."},
				"CNAME": "alias." + host,
				"DMARC_PARSED": map[string]any{
					"policy":           "reject",
					"subdomain_policy": "quarantine",
					"record":           "v=DMARC1; p=reject",
				},
				"SOA": map[string]any{
					"zone": "example.com", "mname": "ns1.example.com", "rname": "hostmaster.example.com", "serial": 2026010101, "record": "ns1.example.com. hostmaster.example.com. 2026010101",
				},
				"MTA_STS": map[string]any{"mode": "enforce", "policy_url": "https://mta-sts.example.com/.well-known/mta-sts.txt", "version": "STSv1"},
				"DNSSEC":  map[string]any{"status": "signed", "zone": "example.com", "signed": true},
				"CAA":     []any{map[string]any{"tag": "issue", "value": "letsencrypt.org", "flags": 128}},
				"BIMI":    map[string]any{"record": "v=BIMI1; l=https://example.com/logo.svg", "logo_url": "https://example.com/logo.svg", "authority": ""},
			},
			"crawl": map[string]any{
				"security_txt": map[string]any{
					"contacts": []any{"mailto:security@example.com"},
					"source":   "well-known",
				},
			},
			"traceroute": map[string]any{
				"vantages": []any{
					map[string]any{
						"id":    "local",
						"label": "Local scanner",
						"hops": []any{
							map[string]any{"hop": 1, "ip": "192.0.2.1", "rtt_ms": 1.5, "timeout": false, "country": "US", "city": "Ashburn", "latitude": 39.04, "longitude": -77.48},
							map[string]any{"hop": 2, "ip": hop2, "rtt_ms": 12.3, "timeout": false, "country": "US", "city": "Reston"},
						},
					},
				},
			},
			"enrichment": map[string]any{
				"wayback": map[string]any{
					"total": 1,
					"urls":  []any{map[string]any{"url": "https://" + host + "/old", "timestamp": "20250101000000"}},
				},
				"shodan": map[string]any{
					"host": map[string]any{"ip": "93.184.216.34", "org": "Example Org"},
				},
			},
		}
	}

	mkSnapshot := func(targetID uuid.UUID, raw map[string]any) *models.Snapshot {
		return &models.Snapshot{
			ID:        uuid.New(),
			TargetID:  targetID,
			ScannedAt: time.Now().Add(-30 * time.Minute),
			DataHash:  uuid.NewString(),
			RawData:   raw,
			ChangeDetails: []models.ChangeDetail{
				{Type: "asn_changed", Severity: "medium", Summary: "Origin ASN changed", Field: "asn.asn", Detail: "AS64500 -> AS15169"},
			},
		}
	}

	snapA1 := mkSnapshot(targetA.ID, rawFor(hostA, sharedHopIP))
	snapA2 := mkSnapshot(targetA.ID, rawFor(hostA, sharedHopIP))
	snapB1 := mkSnapshot(targetB.ID, rawFor(hostB, sharedHopIP))

	for _, pair := range []struct {
		target *models.Target
		snap   *models.Snapshot
	}{
		{targetA, snapA1},
		{targetA, snapA2},
		{targetB, snapB1},
	} {
		if err := client.SyncSnapshot(ctx, pair.target, pair.snap); err != nil {
			t.Fatalf("SyncSnapshot(%s): %v", pair.target.Host, err)
		}
	}
	t.Cleanup(func() {
		_ = client.DeleteTarget(context.Background(), targetA.ID.String())
		_ = client.DeleteTarget(context.Background(), targetB.ID.String())
	})

	if err := client.SyncEnrichment(ctx, targetA.ID.String(), snapA2.ID.String(), time.Now().Unix(), map[string]any{
		"virustotal": map[string]any{"total": 3},
	}); err != nil {
		t.Fatalf("SyncEnrichment: %v", err)
	}

	for _, view := range []string{"infra", "bgp", "traceroute", "peering", "ct", "dns", "cert"} {
		resp, err := client.GetGraphWithOpts(ctx, GraphQueryOpts{TargetID: targetA.ID.String(), View: view})
		if err != nil {
			t.Fatalf("GetGraphWithOpts(view=%s): %v", view, err)
		}
		if len(resp.Nodes) == 0 || len(resp.Edges) == 0 {
			t.Fatalf("view %s returned empty graph: nodes=%d edges=%d", view, len(resp.Nodes), len(resp.Edges))
		}
		if len(resp.Events) == 0 {
			t.Fatalf("view %s returned no intel events", view)
		}
	}

	compare, err := client.GetGraphWithOpts(ctx, GraphQueryOpts{
		TargetID:          targetA.ID.String(),
		View:              "infra",
		SnapshotID:        snapA2.ID.String(),
		CompareSnapshotID: snapA1.ID.String(),
		CompareMode:       "snapshot",
	})
	if err != nil {
		t.Fatalf("GetGraphWithOpts(snapshot compare): %v", err)
	}
	if compare.TopologyDiff == nil {
		t.Fatal("expected topology diff for snapshot comparison")
	}

	globalInfra, err := client.GetGraph(ctx, "", "infra")
	if err != nil {
		t.Fatalf("GetGraph(global infra): %v", err)
	}
	foundCluster := false
	for _, cluster := range globalInfra.Clusters {
		if cluster.TargetCount >= 2 {
			foundCluster = true
		}
	}
	if !foundCluster {
		t.Fatalf("expected infra cluster for targets sharing JARM/favicon/issuer, got %#v", globalInfra.Clusters)
	}

	traceResp, err := client.GetGraphWithOpts(ctx, GraphQueryOpts{TargetID: targetA.ID.String(), View: "traceroute"})
	if err != nil {
		t.Fatalf("GetGraphWithOpts(traceroute): %v", err)
	}
	if len(traceResp.Paths) == 0 || len(traceResp.SharedHops) == 0 {
		t.Fatalf("expected traceroute paths and shared hops, got paths=%d shared=%d", len(traceResp.Paths), len(traceResp.SharedHops))
	}

	bgpResp, err := client.GetGraphWithOpts(ctx, GraphQueryOpts{TargetID: targetA.ID.String(), View: "bgp"})
	if err != nil {
		t.Fatalf("GetGraphWithOpts(bgp): %v", err)
	}
	if len(bgpResp.ASPaths) == 0 {
		t.Fatal("expected BGP AS paths")
	}

	peeringResp, err := client.GetGraphWithOpts(ctx, GraphQueryOpts{TargetID: targetA.ID.String(), View: "peering"})
	if err != nil {
		t.Fatalf("GetGraphWithOpts(peering): %v", err)
	}
	if len(peeringResp.PeeringIX) == 0 {
		t.Fatal("expected peering IX entries")
	}

	certResp, err := client.GetGraphWithOpts(ctx, GraphQueryOpts{TargetID: targetA.ID.String(), View: "cert"})
	if err != nil {
		t.Fatalf("GetGraphWithOpts(cert): %v", err)
	}
	if len(certResp.SharedSANs) == 0 {
		t.Fatal("expected shared SANs across targets")
	}

	if err := client.DeleteTarget(ctx, targetB.ID.String()); err != nil {
		t.Fatalf("DeleteTarget: %v", err)
	}
	events, err := client.GetIntelEvents(ctx, targetA.ID.String(), 50)
	if err != nil {
		t.Fatalf("GetIntelEvents: %v", err)
	}
	if len(events) == 0 {
		t.Fatal("expected intel events for target A")
	}
}
