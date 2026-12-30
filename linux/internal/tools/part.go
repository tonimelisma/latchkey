package tools

import "fmt"

// Part is the length characters of text from offset on, with how to read on after them; most is what one answer holds.
// What it returns first is how long the whole text is.
func Part(text string, offset, length, most int) (total int, part string, err error) {
	runes := []rune(text)
	total = len(runes)
	if offset > total {
		return total, "", fmt.Errorf("%d characters; offset %d is past its end", total, offset)
	}
	end := offset + min(length, most, total-offset)
	part = string(runes[offset:end])
	if end < total {
		part += fmt.Sprintf("\n\n(Shortened to fit: read on with offset %d.)", end)
	}
	return total, part, nil
}
