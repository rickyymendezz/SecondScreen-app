package main

import (
	"bytes"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"strconv"
	"strings"
)

// Apple's USB service speaks XML property lists. This covers the few kinds it uses:
// dictionaries, arrays, strings, whole numbers and booleans. Anything else is skipped.

var errPlist = errors.New("unreadable property list")

type dict = map[string]any

func writePlist(values dict) []byte {
	var b bytes.Buffer
	b.WriteString(xml.Header)
	b.WriteString(`<plist version="1.0"><dict>`)
	for key, value := range values {
		fmt.Fprintf(&b, "<key>%s</key>", escape(key))
		switch v := value.(type) {
		case int:
			fmt.Fprintf(&b, "<integer>%d</integer>", v)
		case string:
			fmt.Fprintf(&b, "<string>%s</string>", escape(v))
		default:
			panic(fmt.Sprintf("property list: unsupported %T", value))
		}
	}
	b.WriteString("</dict></plist>")
	return b.Bytes()
}

func escape(s string) string {
	var b strings.Builder
	xml.EscapeText(&b, []byte(s))
	return b.String()
}

func readPlist(data []byte) (dict, error) {
	d := xml.NewDecoder(bytes.NewReader(data))
	for {
		token, err := d.Token()
		if err != nil {
			return nil, errPlist
		}
		if start, ok := token.(xml.StartElement); ok && start.Name.Local == "dict" {
			value, err := readValue(d, start)
			if err != nil {
				return nil, err
			}
			return value.(dict), nil
		}
	}
}

// readValue reads the element that start opened, up to and including its end.
func readValue(d *xml.Decoder, start xml.StartElement) (any, error) {
	switch start.Name.Local {
	case "dict":
		values, key := dict{}, ""
		err := eachChild(d, func(child xml.StartElement) error {
			if child.Name.Local == "key" {
				return d.DecodeElement(&key, &child)
			}
			value, err := readValue(d, child)
			values[key] = value
			return err
		})
		return values, err
	case "array":
		var values []any
		err := eachChild(d, func(child xml.StartElement) error {
			value, err := readValue(d, child)
			values = append(values, value)
			return err
		})
		return values, err
	case "true", "false":
		return start.Name.Local == "true", d.Skip()
	case "string", "integer":
		var text string
		if err := d.DecodeElement(&text, &start); err != nil {
			return nil, errPlist
		}
		if start.Name.Local == "string" {
			return text, nil
		}
		number, err := strconv.Atoi(strings.TrimSpace(text))
		if err != nil {
			return nil, errPlist
		}
		return number, nil
	default:
		return nil, d.Skip()
	}
}

func eachChild(d *xml.Decoder, visit func(xml.StartElement) error) error {
	for {
		token, err := d.Token()
		if errors.Is(err, io.EOF) || err != nil {
			return errPlist
		}
		switch t := token.(type) {
		case xml.StartElement:
			if err := visit(t); err != nil {
				return err
			}
		case xml.EndElement:
			return nil
		}
	}
}
