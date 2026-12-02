module langserver

import json2
import vcss

struct CssColorLiteral {
	start_span vcss.Span
	end_span   vcss.Span
	text       string
	red        f64
	green      f64
	blue       f64
	alpha      f64
}

fn is_hex_digit(c u8) bool {
	return (c >= `0` && c <= `9`) || (c >= `a` && c <= `f`) || (c >= `A` && c <= `F`)
}

fn hex_nibble(c u8) int {
	if c >= `0` && c <= `9` {
		return int(c - `0`)
	}
	if c >= `a` && c <= `f` {
		return int(c - `a`) + 10
	}
	return int(c - `A`) + 10
}

fn parse_hex_literal(text string) ?CssColorLiteral {
	if !text.starts_with('#') || text.len < 4 {
		return none
	}
	hex := text[1..]
	mut r := 0
	mut g := 0
	mut b := 0
	mut a := 1.0
	match hex.len {
		3 {
			r = hex_nibble(hex[0]) * 17
			g = hex_nibble(hex[1]) * 17
			b = hex_nibble(hex[2]) * 17
		}
		4 {
			r = hex_nibble(hex[0]) * 17
			g = hex_nibble(hex[1]) * 17
			b = hex_nibble(hex[2]) * 17
			a = f64(hex_nibble(hex[3]) * 17) / 255.0
		}
		6 {
			r = hex_nibble(hex[0]) * 16 + hex_nibble(hex[1])
			g = hex_nibble(hex[2]) * 16 + hex_nibble(hex[3])
			b = hex_nibble(hex[4]) * 16 + hex_nibble(hex[5])
		}
		8 {
			r = hex_nibble(hex[0]) * 16 + hex_nibble(hex[1])
			g = hex_nibble(hex[2]) * 16 + hex_nibble(hex[3])
			b = hex_nibble(hex[4]) * 16 + hex_nibble(hex[5])
			a = f64(hex_nibble(hex[6]) * 16 + hex_nibble(hex[7])) / 255.0
		}
		else {
			return none
		}
	}
	return CssColorLiteral{
		text:  text
		red:   f64(r) / 255.0
		green: f64(g) / 255.0
		blue:  f64(b) / 255.0
		alpha: a
	}
}

fn parse_color_number(text string) ?f64 {
	value := text.trim_space()
	if value == '' {
		return none
	}
	if value.ends_with('%') {
		return value[..value.len - 1].f64() / 100.0
	}
	if value.ends_with('deg') {
		return value[..value.len - 3].f64()
	}
	return value.f64()
}

fn parse_rgb_component(text string) ?f64 {
	value := text.trim_space()
	if value == '' {
		return none
	}
	if value.ends_with('%') {
		return value[..value.len - 1].f64() * 2.55
	}
	return value.f64()
}

fn split_color_args(inner string) []string {
	mut parts := []string{}
	if inner.contains(',') {
		for part in inner.split(',') {
			parts << part.trim_space()
		}
		return parts
	}
	normalized := inner.replace('/', ' ').replace('\t', ' ').replace('\n', ' ')
	for part in normalized.split(' ') {
		if part.trim_space() != '' {
			parts << part.trim_space()
		}
	}
	return parts
}

fn parse_rgb_function(inner string) ?CssColorLiteral {
	parts := split_color_args(inner)
	if parts.len < 3 {
		return none
	}
	r := parse_rgb_component(parts[0]) or { return none }
	g := parse_rgb_component(parts[1]) or { return none }
	b := parse_rgb_component(parts[2]) or { return none }
	a := if parts.len >= 4 { parse_color_number(parts[3]) or { 1.0 } } else { 1.0 }
	return CssColorLiteral{
		red:   r / 255.0
		green: g / 255.0
		blue:  b / 255.0
		alpha: a
	}
}

fn hsl_to_rgb(h f64, s f64, l f64) (f64, f64, f64) {
	if s == 0 {
		return l, l, l
	}
	mut hue_degrees := h
	for hue_degrees < 0 {
		hue_degrees += 360
	}
	for hue_degrees >= 360 {
		hue_degrees -= 360
	}
	hue := hue_degrees / 360.0
	q := if l < 0.5 { l * (1 + s) } else { l + s - l * s }
	p := 2 * l - q
	hue_to_rgb := fn (p f64, q f64, t f64) f64 {
		mut tt := t
		if tt < 0 {
			tt += 1
		}
		if tt > 1 {
			tt -= 1
		}
		if tt < 1.0 / 6.0 {
			return p + (q - p) * 6 * tt
		}
		if tt < 1.0 / 2.0 {
			return q
		}
		if tt < 2.0 / 3.0 {
			return p + (q - p) * (2.0 / 3.0 - tt) * 6
		}
		return p
	}
	return hue_to_rgb(p, q, hue + 1.0 / 3.0), hue_to_rgb(p, q, hue), hue_to_rgb(p, q, hue - 1.0 / 3.0)
}

fn parse_hsl_function(inner string) ?CssColorLiteral {
	parts := split_color_args(inner)
	if parts.len < 3 {
		return none
	}
	h := parse_color_number(parts[0]) or { return none }
	s := parse_color_number(parts[1]) or { return none }
	l := parse_color_number(parts[2]) or { return none }
	a := if parts.len >= 4 { parse_color_number(parts[3]) or { 1.0 } } else { 1.0 }
	r, g, b := hsl_to_rgb(h, s, l)
	return CssColorLiteral{
		red:   r
		green: g
		blue:  b
		alpha: a
	}
}

fn matching_paren(text string, open int) int {
	mut depth := 0
	mut i := open
	for i < text.len {
		match text[i] {
			`(` { depth++ }
			`)` {
				depth--
				if depth == 0 {
					return i
				}
			}
			else {}
		}
		i++
	}
	return -1
}

fn collect_value_colors(doc Document, value string, base_offset int) []CssColorLiteral {
	mut out := []CssColorLiteral{}
	mut i := 0
	for i < value.len {
		if value[i] == `"` || value[i] == `'` {
			quote := value[i]
			i++
			for i < value.len {
				if value[i] == `\\` {
					i += 2
					continue
				}
				if value[i] == quote {
					i++
					break
				}
				i++
			}
			continue
		}
		if value[i] == `#` {
			mut j := i + 1
			for j < value.len && is_hex_digit(value[j]) {
				j++
			}
			length := j - i - 1
			if length == 3 || length == 4 || length == 6 || length == 8 {
				text := value[i..j]
				if color := parse_hex_literal(text) {
					out << CssColorLiteral{
						text:       color.text
						red:        color.red
						green:      color.green
						blue:       color.blue
						alpha:      color.alpha
						start_span: doc_span_at_offset(doc, base_offset + i)
						end_span:   doc_span_at_offset(doc, base_offset + j)
					}
				}
				i = j
				continue
			}
		}
		if value[i].is_letter() {
			start := i
			mut j := i
			for j < value.len && (value[j].is_letter() || value[j] == `-`) {
				j++
			}
			name := value[start..j].to_lower()
			if name in ['rgb', 'rgba', 'hsl', 'hsla'] && j < value.len && value[j] == `(` {
				close := matching_paren(value, j)
				if close > j {
					inner := value[j + 1..close]
					parsed := if name.starts_with('rgb') {
						parse_rgb_function(inner)
					} else {
						parse_hsl_function(inner)
					}
					if color := parsed {
						text := value[start..close + 1]
						out << CssColorLiteral{
							text:       text
							red:        color.red
							green:      color.green
							blue:       color.blue
							alpha:      color.alpha
							start_span: doc_span_at_offset(doc, base_offset + start)
							end_span:   doc_span_at_offset(doc, base_offset + close + 1)
						}
					}
					i = close + 1
					continue
				}
			}
			i = j
			continue
		}
		i++
	}
	return out
}

fn document_colors(doc Document) []CssColorLiteral {
	mut out := []CssColorLiteral{}
	for decl in doc.parsed.index.css_decls {
		if decl.value_text == '' || decl.value_span.offset <= 0 {
			continue
		}
		out << collect_value_colors(doc, decl.value_text, decl.value_span.offset)
	}
	out.sort_with_compare(fn (a &CssColorLiteral, b &CssColorLiteral) int {
		return a.start_span.offset - b.start_span.offset
	})
	return out
}

fn css_color_range(color CssColorLiteral) map[string]json2.Any {
	start_line := if color.start_span.line > 0 { color.start_span.line - 1 } else { 0 }
	end_line := if color.end_span.line > 0 { color.end_span.line - 1 } else { start_line }
	return lsp_range_map(start_line, color.start_span.col - 1, end_line, color.end_span.col - 1)
}

fn document_color_payload(doc Document) []json2.Any {
	mut out := []json2.Any{}
	for color in document_colors(doc) {
		out << json2.Any(map[string]json2.Any{
			'range': css_color_range(color)
			'color': map[string]json2.Any{
				'red':   color.red
				'green': color.green
				'blue':  color.blue
				'alpha': color.alpha
			}
		})
	}
	return out
}

fn hex_byte(value f64) string {
	mut n := int(value * 255.0 + 0.5)
	if n < 0 {
		n = 0
	}
	if n > 255 {
		n = 255
	}
	hex := n.hex()
	return if hex.len == 1 { '0' + hex } else { hex }
}

fn css_hex_from_rgb(r f64, g f64, b f64, a f64) string {
	mut out := '#${hex_byte(r)}${hex_byte(g)}${hex_byte(b)}'
	if a < 1.0 {
		out += hex_byte(a)
	}
	return out
}

fn css_rgb_from_rgb(r f64, g f64, b f64, a f64) string {
	ri := int(r * 255.0 + 0.5)
	gi := int(g * 255.0 + 0.5)
	bi := int(b * 255.0 + 0.5)
	if a < 1.0 {
		return 'rgba(${ri}, ${gi}, ${bi}, ${a})'
	}
	return 'rgb(${ri}, ${gi}, ${bi})'
}

fn css_hsl_from_rgb(r f64, g f64, b f64, a f64) string {
	max := if r > g {
		if r > b { r } else { b }
	} else {
		if g > b { g } else { b }
	}
	min := if r < g {
		if r < b { r } else { b }
	} else {
		if g < b { g } else { b }
	}
	l := (max + min) / 2
	if max == min {
		return if a < 1.0 { 'hsla(0, 0%, ${l * 100}%, ${a})' } else { 'hsl(0, 0%, ${l * 100}%)' }
	}
	d := max - min
	s := if l > 0.5 { d / (2 - max - min) } else { d / (max + min) }
	mut h := if max == r {
		(g - b) / d + if g < b { 6 } else { 0 }
	} else if max == g {
		(b - r) / d + 2
	} else {
		(r - g) / d + 4
	}
	h *= 60
	if a < 1.0 {
		return 'hsla(${int(h)}, ${int(s * 100)}%, ${int(l * 100)}%, ${a})'
	}
	return 'hsl(${int(h)}, ${int(s * 100)}%, ${int(l * 100)}%)'
}

fn color_presentations_payload(params json2.Any) []json2.Any {
	color := any_map(any_get(params, 'color'))
	r := any_float(any_mget(color, 'red'))
	g := any_float(any_mget(color, 'green'))
	b := any_float(any_mget(color, 'blue'))
	a := any_float(any_mget(color, 'alpha'))
	range := any_get(params, 'range')
	mut out := []json2.Any{}
	for text in [css_hex_from_rgb(r, g, b, a), css_rgb_from_rgb(r, g, b, a),
		css_hsl_from_rgb(r, g, b, a)] {
		out << json2.Any(map[string]json2.Any{
			'label':    text
			'textEdit': map[string]json2.Any{
				'range':   range
				'newText': text
			}
		})
	}
	return out
}

fn any_float(v json2.Any) f64 {
	if v is f64 {
		return v
	}
	if v is int {
		return f64(v)
	}
	if v is i64 {
		return f64(v)
	}
	return 0
}

fn css_color_hover_at(doc Document, line int, character int) ?string {
	offset := doc_offset(doc, line, character)
	for color in document_colors(doc) {
		if offset >= color.start_span.offset && offset <= color.end_span.offset {
			return 'CSS color `${color.text}`\n\n```css\n${css_hex_from_rgb(color.red, color.green, color.blue, color.alpha)}\n${css_rgb_from_rgb(color.red, color.green, color.blue, color.alpha)}\n```'
		}
	}
	return none
}
