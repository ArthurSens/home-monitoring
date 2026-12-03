// Verify the collection stack without requiring local telemetry databases.
package main

import (
	"bufio"
	"errors"
	"flag"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"time"
)

var platformServices = []string{"blackbox_exporter", "node_exporter", "otel-collector", "alloy"}
var client = &http.Client{Timeout: 10 * time.Second}

func main() {
	noStart := flag.Bool("no-start", false, "verify services without starting them")
	start := flag.Bool("start", true, "start platform services before verification")
	timeout := flag.Int("timeout", 180, "readiness and export timeout in seconds")
	flag.Parse()
	if err := run(*start && !*noStart, time.Duration(*timeout)*time.Second); err != nil {
		fmt.Fprintln(os.Stderr, "[fail]", err)
		_ = compose("ps", "--all")
		_ = compose("logs", "--no-color", "--tail=60", "otel-collector", "alloy")
		os.Exit(1)
	}
	fmt.Println("[pass] collection stack verification completed")
}

func run(start bool, timeout time.Duration) error {
	if timeout <= 0 {
		return errors.New("--timeout must be positive")
	}
	if err := compose("config", "--quiet"); err != nil {
		return err
	}
	if start {
		if err := compose(append([]string{"up", "-d"}, platformServices...)...); err != nil {
			return err
		}
	}
	if err := wait(timeout, "platform services running", func() error {
		output, err := composeOutput("ps", "--status", "running", "--services")
		if err != nil {
			return err
		}
		running := "\n" + strings.TrimSpace(string(output)) + "\n"
		for _, service := range platformServices {
			if !strings.Contains(running, "\n"+service+"\n") {
				return fmt.Errorf("%s is not running", service)
			}
		}
		for _, service := range []string{"prometheus", "loki", "tempo", "pyroscope", "grafana", "alertmanager"} {
			if strings.Contains(running, "\n"+service+"\n") {
				return fmt.Errorf("retired service %s is still running", service)
			}
		}
		return nil
	}); err != nil {
		return err
	}
	for _, endpoint := range []string{"http://localhost:" + env("COLLECTOR_HEALTH_PORT", "13133") + "/", alloyURL() + "/-/ready"} {
		if err := wait(timeout, endpoint+" ready", func() error { _, err := get(endpoint); return err }); err != nil {
			return err
		}
	}
	// Require new successful exports during this verification, rather than historical counters.
	baseline := map[string]float64{}
	signals := []string{"metric_points", "log_records", "spans"}
	initial, err := get("http://localhost:" + env("COLLECTOR_METRICS_PORT", "8888") + "/metrics")
	if err != nil {
		return err
	}
	for _, signal := range signals {
		baseline[signal] = metricSum(initial, "otelcol_exporter_sent_"+signal, `exporter="otlp_http/grafana_cloud"`)
	}
	initialProfiles, err := get(alloyURL() + "/metrics")
	if err != nil {
		return err
	}
	profilesBaseline := metricSum(initialProfiles, "pyroscope_write_sent_profiles_total", "")
	for _, signal := range signals {
		if err := wait(timeout, "collector exports new "+signal, func() error {
			body, err := get("http://localhost:" + env("COLLECTOR_METRICS_PORT", "8888") + "/metrics")
			if err != nil {
				return err
			}
			if metricSum(body, "otelcol_exporter_sent_"+signal, `exporter="otlp_http/grafana_cloud"`) <= baseline[signal] {
				return errors.New("no new successful exports")
			}
			return nil
		}); err != nil {
			return err
		}
	}
	if err := wait(timeout, "Alloy exports new profiles", func() error {
		body, err := get(alloyURL() + "/metrics")
		if err != nil {
			return err
		}
		if metricSum(body, "pyroscope_write_sent_profiles_total", "") <= profilesBaseline {
			return errors.New("no new successful profile exports")
		}
		return nil
	}); err != nil {
		return err
	}
	return nil
}

func composeArgs(args ...string) []string {
	command := strings.Fields(os.Getenv("COMPOSE"))
	if len(command) == 0 {
		command = []string{"docker", "compose"}
	}
	return append(command, args...)
}
func compose(args ...string) error {
	command := composeArgs(args...)
	cmd := exec.Command(command[0], command[1:]...)
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	return cmd.Run()
}
func composeOutput(args ...string) ([]byte, error) {
	command := composeArgs(args...)
	return exec.Command(command[0], command[1:]...).CombinedOutput()
}
func get(endpoint string) (string, error) {
	resp, err := client.Get(endpoint)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return "", err
	}
	if resp.StatusCode/100 != 2 {
		return "", fmt.Errorf("%s returned %s", endpoint, resp.Status)
	}
	return string(body), nil
}
func metricSum(body, name, label string) float64 {
	var sum float64
	scan := bufio.NewScanner(strings.NewReader(body))
	for scan.Scan() {
		line := scan.Text()
		if !(strings.HasPrefix(line, name+"{") || strings.HasPrefix(line, name+" ")) || !strings.Contains(line, label) {
			continue
		}
		fields := strings.Fields(line)
		if len(fields) < 2 {
			continue
		}
		value, err := strconv.ParseFloat(fields[len(fields)-1], 64)
		if err == nil {
			sum += value
		}
	}
	return sum
}
func wait(timeout time.Duration, description string, check func() error) error {
	deadline := time.Now().Add(timeout)
	for {
		err := check()
		if err == nil {
			fmt.Println("[pass]", description)
			return nil
		}
		if time.Now().After(deadline) {
			return fmt.Errorf("%s: %w", description, err)
		}
		time.Sleep(3 * time.Second)
	}
}

func env(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}
func alloyURL() string { return "http://localhost:" + env("ALLOY_HTTP_PORT", "12345") }
