// Embeds pluginloader.lua in otb: writes pluginloader.inc (a Pascal string
// constant). The Go twin of lua2inc.py; both write the same file.
//
//	go run tools/lua2inc.go          (from the source directory or tools/)
//	go run tools/lua2inc.go <dir>    (the directory holding pluginloader.lua)
package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

func sourceDir() (string, error) {
	if len(os.Args) > 1 {
		return os.Args[1], nil
	}
	for _, d := range []string{".", ".."} {
		if _, err := os.Stat(filepath.Join(d, "pluginloader.lua")); err == nil {
			return d, nil
		}
	}
	return "", fmt.Errorf("pluginloader.lua not found here or in the parent directory (pass its directory)")
}

func main() {
	dir, err := sourceDir()
	if err != nil {
		fail(err.Error())
	}
	src := filepath.Join(dir, "pluginloader.lua")
	dst := filepath.Join(dir, "pluginloader.inc")
	data, err := os.ReadFile(src)
	if err != nil {
		fail(err.Error())
	}
	text := strings.ReplaceAll(string(data), "\r\n", "\n")
	lines := strings.Split(text, "\n")
	if len(lines) > 0 && lines[len(lines)-1] == "" {
		lines = lines[:len(lines)-1]
	}
	out := []string{
		"{ generated from pluginloader.lua by tools/lua2inc.py or tools/lua2inc.go - do not edit }",
		"const",
		"  PluginLoaderCode =",
	}
	for i, l := range lines {
		for _, c := range l {
			if c > 126 || (c < 32 && c != '\t') {
				fail(fmt.Sprintf("line %d: use plain ASCII in pluginloader.lua", i+1))
			}
		}
		l = strings.ReplaceAll(l, "\t", "  ")
		l = strings.ReplaceAll(l, "'", "''")
		end := " +"
		if i == len(lines)-1 {
			end = ";"
		}
		out = append(out, fmt.Sprintf("    '%s'#10%s", l, end))
	}
	if err := os.WriteFile(dst, []byte(strings.Join(out, "\n")+"\n"), 0o644); err != nil {
		fail(err.Error())
	}
	fmt.Println("wrote", filepath.Clean(dst), len(lines), "lines")
}

func fail(msg string) {
	fmt.Fprintln(os.Stderr, msg)
	os.Exit(1)
}
