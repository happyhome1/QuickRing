package main

import (
	"math"
	"strconv"
)

// The glass and the ribbon are sampled at physical pixel centers. Each edge
// spans one physical pixel, including at 125% and 150% desktop scaling.
// Output is premultiplied BGRA for a top-down Windows DIB.
type orbFrame struct {
	side                 int32
	count                int
	urgent, night, hover bool
}

func orbSide(size string, dpi int32) int32 {
	dip := int32(52) // 44 visible + shadow
	switch size {
	case "small":
		dip = 44
	case "large":
		dip = 60
	}
	return (dip*clamp(dpi, 72, 768) + 48) / 96
}

type tint struct{ r, g, b float64 }

func fraction(v float64) float64 { return max(0, min(1, v)) }
func (a tint) toward(b tint, v float64) tint {
	v = fraction(v)
	return tint{a.r + (b.r-a.r)*v, a.g + (b.g-a.g)*v, a.b + (b.b-a.b)*v}
}
func orbPixels(frame orbFrame) []byte {
	side := int(frame.side)
	pix := make([]byte, side*side*4)
	scale := float64(side) / 52
	white := tint{255, 255, 255}
	blue := tint{19, 112, 246}
	teal := tint{8, 222, 244}
	violet := tint{124, 79, 247}
	sky, base := white, tint{210, 228, 255}
	edge, ink := white, tint{15, 56, 119}
	if frame.night {
		sky, base = tint{39, 61, 99}, tint{14, 25, 51}
		edge, ink = tint{131, 176, 230}, tint{239, 249, 255}
		blue, violet = tint{44, 154, 255}, tint{167, 126, 255}
	}
	mask := orbNumber(frame)
	for row := 0; row < side; row++ {
		y := (float64(row)+0.5)/scale - 25
		for col := 0; col < side; col++ {
			x := (float64(col)+0.5)/scale - 26
			i := (row*side + col) * 4
			r := math.Sqrt(x*x + y*y)
			shadow := fraction((26 - math.Sqrt(x*x+(y-1.7)*(y-1.7))) / 6.5)
			alpha := .32 * shadow * shadow
			color := tint{14, 36, 78}
			coverage := fraction((22-r)*scale + .5)
			if coverage > 0 {
				glass := sky.toward(base, .42+.012*x+.019*y)
				glass = glass.toward(white, .15*fraction(1-(x*x+(y+10)*(y+10))/220))
				glass = glass.toward(edge, .85*fraction((r-20.65)*scale))
				glass = glass.toward(blue, .11*fraction(1-math.Abs(r-19.8)/1.1))
				if r > 4 && r < 20.5 {
					u, v := x/r, y/r
					wave := u * (u*u - 3*v*v)
					phase := v * (3*u*u - v*v)
					inner, outer := 14.1+.75*wave, 17.5+.62*phase
					if frame.count == 0 {
						inner, outer = 9.5-2.55*wave, 16.6+1.55*wave+.45*phase
					}
					t := (r - inner) / (outer - inner)
					accent := blue.toward(teal, .48-.45*v+.43*phase-.5*t)
					accent = accent.toward(violet, .26+.43*u+.32*wave+.48*(t-.55))
					accent = accent.toward(white, .26*fraction(1-math.Abs(t-.55)*2.3))
					if frame.night {
						accent = accent.toward(white, .12)
					}
					if frame.hover {
						accent = accent.toward(white, .2)
					}
					dist := min(r-inner, outer-r)
					glass = glass.toward(accent, .18*fraction(1+dist/3.6))
					glass = glass.toward(accent, fraction(.5+dist*scale))
				}
				if mask != nil {
					glass = glass.toward(ink, mask[i/4])
				}
				body := coverage * .98
				alpha = body + (1-body)*alpha
				color = color.toward(glass, body/alpha)
			}
			if frame.urgent {
				d := math.Sqrt((x-14.6)*(x-14.6) + (y+14.6)*(y+14.6))
				if d < 6 {
					accent := sky.toward(tint{254, 76, 68}, fraction((3.6-d)*scale+.5))
					a := fraction((5-d)*scale + .5)
					alpha = a + (1-a)*alpha
					if alpha > 0 {
						color = color.toward(accent, a/alpha)
					}
				}
			}
			pix[i], pix[i+1], pix[i+2], pix[i+3] = byte(color.b*alpha+.5), byte(color.g*alpha+.5), byte(color.r*alpha+.5), byte(255*alpha+.5)
		}
	}
	return pix
}

// Rounded, tabular strokes in a 7x11 design grid. A pair is a line endpoint,
// six coordinates are a cubic curve. No font lookup or extra browser surface.
var numerals = map[rune][][]float64{
	'0': {{3.5, 0}, {8.2, 0, 8.2, 11, 3.5, 11}, {-1.2, 11, -1.2, 0, 3.5, 0}},
	'1': {{1, 2.1}, {4, 0}, {4, 11}},
	'2': {{.2, 2.6}, {1, -1.5, 7.6, -.7, 6.8, 3.3}, {6.5, 5.4, 2, 8, .1, 11}, {7, 11}},
	'3': {{.4, 1.6}, {2.7, -1.5, 6.6, 0, 6.5, 2.5}, {6.5, 4.3, 5, 5.2, 3.1, 5.2}, {8.9, 5.1, 8.1, 11, 3.6, 11}, {1.8, 11, .8, 10.2, .2, 9.2}},
	'4': {{5.5, 11}, {5.5, 0}, {4.7, 0}, {-.2, 7.5}, {7.3, 7.5}},
	'5': {{6.5, 0}, {1, 0}, {.5, 5.1}, {5.1, 2.5, 7, 5.4, 6.9, 7.5}, {6.9, 10.8, 2.6, 12.6, .2, 9.4}},
	'6': {{6.3, 1.1}, {3, -2, 0, 1.6, 0, 6.9}, {0, 12.2, 6.9, 12.2, 6.9, 7.5}, {6.9, 3.3, .2, 3.1, .2, 7.5}},
	'7': {{0, 0}, {7, 0}, {2, 11}},
	'8': {{3.5, 5.2}, {-.9, 5.2, -.9, 0, 3.5, 0}, {7.9, 0, 7.9, 5.2, 3.5, 5.2}, {-1.2, 5.2, -1.2, 11, 3.5, 11}, {8.2, 11, 8.2, 5.2, 3.5, 5.2}},
	'9': {{.6, 9.9}, {4, 13, 7, 9.4, 7, 4.1}, {7, -1.2, .1, -1.2, .1, 3.5}, {.1, 7.7, 6.8, 7.9, 6.8, 3.5}},
	'+': {{.5, 5.5}, {6.5, 5.5}, {}, {3.5, 2.5}, {3.5, 8.5}},
}

func orbNumber(f orbFrame) []float64 {
	if f.count <= 0 {
		return nil
	}
	s := strconv.Itoa(f.count)
	if f.count > 99 {
		s = "99+"
	}
	size := int(f.side)
	scale := float64(size) / 52
	step := []float64{0, 1.31, 1.02, .76}[len(s)] * scale
	x0 := 26*scale - (float64(len(s)-1)*10+7)*step/2
	y0 := 25*scale - 5.5*step
	mask := make([]float64, size*size)
	radius := step * 1.04
	line := func(a, b, x, y float64) {
		dx, dy := x-a, y-b
		len2 := dx*dx + dy*dy
		if len2 == 0 {
			return
		}
		for row := max(0, int(min(b, y)-radius-1)); row <= min(size-1, int(max(b, y)+radius+1)); row++ {
			for col := max(0, int(min(a, x)-radius-1)); col <= min(size-1, int(max(a, x)+radius+1)); col++ {
				u, v := float64(col)+.5-a, float64(row)+.5-b
				t := fraction((u*dx + v*dy) / len2)
				u, v = u-t*dx, v-t*dy
				i := row*size + col
				mask[i] = max(mask[i], fraction(radius+.5-math.Sqrt(u*u+v*v)))
			}
		}
	}
	for _, symbol := range s {
		var x, y float64
		move := true
		for _, cmd := range numerals[symbol] {
			if len(cmd) == 0 {
				move = true
				continue
			}
			if len(cmd) == 2 {
				u, v := x0+cmd[0]*step, y0+cmd[1]*step
				if !move {
					line(x, y, u, v)
				}
				x, y, move = u, v, false
				continue
			}
			a, b := x, y
			for j := 1; j <= 14; j++ {
				t := float64(j) / 14
				k := 1 - t
				coord := func(start, origin float64, d int) float64 {
					return k*k*k*start + 3*k*k*t*(origin+step*cmd[d]) + 3*k*t*t*(origin+step*cmd[d+2]) + t*t*t*(origin+step*cmd[d+4])
				}
				u, v := coord(a, x0, 0), coord(b, y0, 1)
				line(x, y, u, v)
				x, y = u, v
			}
		}
		x0 += 10 * step
	}
	return mask
}
