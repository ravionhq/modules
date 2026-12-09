package uitemplates

import (
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/expr-lang/expr"
	"gopkg.in/yaml.v3"
)

// maxExpressionNodes matches the per-expression AST node limit of the Ravion
// template engine. A larger expression fails to compile when the module UI
// is refreshed after an apply.
const maxExpressionNodes = 2000

func TestElastiCacheMetrics(t *testing.T) {
	expression := uiExpression(t, filepath.Join("..", "..", "cache", "elasticache", "rvn-elasticache-definition.yml"), "metrics")

	stack := map[string]interface{}{
		"output": map[string]interface{}{
			"region":                              "us-east-1",
			"cluster_id":                          "app-cache",
			"replication_group_id":                "app-cache",
			"replication_group_member_cluster_id": "app-cache-001",
		},
	}

	tests := []struct {
		name           string
		input          map[string]interface{}
		wantCount      int
		wantDimensions map[string]map[string]interface{}
	}{
		{
			name:      "redis replication group",
			input:     map[string]interface{}{"serverless_enabled": false, "engine": "redis"},
			wantCount: 21,
			wantDimensions: map[string]map[string]interface{}{
				"redis_engine_cpu_utilization":              {"CacheClusterId": "app-cache-001"},
				"redis_database_memory_counted_for_evict":   {"ReplicationGroupId": "app-cache"},
				"redis_database_capacity_counted_for_evict": {"ReplicationGroupId": "app-cache"},
			},
		},
		{
			name:      "valkey replication group",
			input:     map[string]interface{}{"serverless_enabled": false, "engine": "valkey"},
			wantCount: 21,
			wantDimensions: map[string]map[string]interface{}{
				"redis_replication_lag": {"CacheClusterId": "app-cache-001"},
			},
		},
		{
			name:      "memcached cluster",
			input:     map[string]interface{}{"serverless_enabled": false, "engine": "memcached"},
			wantCount: 27,
			wantDimensions: map[string]map[string]interface{}{
				"memcached_cpu_utilization": {"CacheClusterId": "app-cache"},
			},
		},
		{
			name:      "serverless cache",
			input:     map[string]interface{}{"serverless_enabled": true, "engine": "redis"},
			wantCount: 13,
			wantDimensions: map[string]map[string]interface{}{
				"serverless_cache_hit_rate": {"CacheName": "app-cache"},
			},
		},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			input := map[string]interface{}{"name": "app-cache", "aws_account_id": "123456789012"}
			for key, value := range tc.input {
				input[key] = value
			}
			env := map[string]interface{}{
				"module": map[string]interface{}{"input": input},
				"stack":  stack,
			}

			program, err := expr.Compile(expression, expr.Env(env), expr.MaxNodes(maxExpressionNodes))
			if err != nil {
				t.Fatalf("compile metrics template: %v", err)
			}
			result, err := expr.Run(program, env)
			if err != nil {
				t.Fatalf("run metrics template: %v", err)
			}

			metrics, ok := result.([]interface{})
			if !ok {
				t.Fatalf("metrics template returned %T, want a list", result)
			}
			if len(metrics) != tc.wantCount {
				t.Fatalf("got %d metrics, want %d", len(metrics), tc.wantCount)
			}

			seen := map[string]bool{}
			for _, item := range metrics {
				metric := item.(map[string]interface{})
				id := metric["id"].(string)
				if seen[id] {
					t.Fatalf("duplicate metric id %q", id)
				}
				seen[id] = true

				source := metric["source"].(map[string]interface{})
				if metric["type"] != "line" || source["type"] != "cloudwatch" || source["namespace"] != "AWS/ElastiCache" ||
					source["region"] != "us-east-1" || source["aws_account_id"] != "123456789012" ||
					source["name"] == "" || source["statistic"] == "" || metric["name"] == "" {
					t.Fatalf("metric %q is incomplete: %v", id, metric)
				}
				if want, ok := tc.wantDimensions[id]; ok {
					got := source["dimensions"].(map[string]interface{})
					if len(got) != len(want) {
						t.Fatalf("metric %q dimensions = %v, want %v", id, got, want)
					}
					for key, value := range want {
						if got[key] != value {
							t.Fatalf("metric %q dimensions = %v, want %v", id, got, want)
						}
					}
				}
			}
			for id := range tc.wantDimensions {
				if !seen[id] {
					t.Fatalf("metric %q is missing", id)
				}
			}
		})
	}
}

// TestUITemplatesStayWithinNodeLimit compiles every expression in every
// definition's ui section with the template engine's node limit. Expressions
// that use syntax only the Ravion engine understands fail to parse for other
// reasons; only the node limit is checked here.
func TestUITemplatesStayWithinNodeLimit(t *testing.T) {
	root := filepath.Join("..", "..")
	checked := 0
	err := filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if entry.IsDir() {
			switch entry.Name() {
			case ".git", "node_modules", ".terraform":
				return filepath.SkipDir
			}
			return nil
		}
		if !strings.HasSuffix(path, "-definition.yml") {
			return nil
		}
		for field, template := range uiTemplates(t, path) {
			for _, expression := range templateExpressions(template) {
				checked++
				_, err := expr.Compile(expression, expr.AllowUndefinedVariables(), expr.MaxNodes(maxExpressionNodes))
				if err != nil && strings.Contains(err.Error(), "exceeds maximum allowed nodes") {
					t.Errorf("%s ui.%s: expression exceeds %d nodes; build repeated values once (let, map) instead of repeating them", path, field, maxExpressionNodes)
				}
			}
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if checked == 0 {
		t.Fatal("found no ui template expressions")
	}
}

func uiTemplates(t *testing.T, path string) map[string]string {
	t.Helper()
	source, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read %s: %v", path, err)
	}
	var definition struct {
		Module struct {
			UI map[string]interface{} `yaml:"ui"`
		} `yaml:"module"`
	}
	if err := yaml.Unmarshal(source, &definition); err != nil {
		t.Fatalf("parse %s: %v", path, err)
	}
	templates := map[string]string{}
	for field, value := range definition.Module.UI {
		if template, ok := value.(string); ok && strings.Contains(template, "<<") {
			templates[field] = template
		}
	}
	return templates
}

func uiExpression(t *testing.T, path string, field string) string {
	t.Helper()
	template, ok := uiTemplates(t, path)[field]
	if !ok {
		t.Fatalf("%s has no ui.%s template", path, field)
	}
	expressions := templateExpressions(template)
	if len(expressions) != 1 {
		t.Fatalf("%s ui.%s has %d expressions, want 1", path, field, len(expressions))
	}
	return expressions[0]
}

// templateExpressions returns the bodies of the << >> blocks in template.
func templateExpressions(template string) []string {
	var expressions []string
	for {
		start := strings.Index(template, "<<")
		if start < 0 {
			return expressions
		}
		end := strings.Index(template[start+2:], ">>")
		if end < 0 {
			return expressions
		}
		expressions = append(expressions, strings.TrimSpace(template[start+2:start+2+end]))
		template = template[start+2+end+2:]
	}
}
