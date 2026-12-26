package main

import "math"

type point struct{ X, Y int32 }
type rect struct{ Left, Top, Right, Bottom int32 }
type panelLayout struct {
	origin        point
	width, height int32
	scale         float64
}

func clamp(x, low, high int32) int32 { return max(low, min(x, high)) }
func (r rect) fit(p point, w, h int32) point {
	return point{clamp(p.X, r.Left, r.Right-w), clamp(p.Y, r.Top, r.Bottom-h)}
}
func (r rect) place(cursor point, dpi int32) panelLayout {
	// Match RingUI's 1040 x 550 composition, even on portrait displays, on
	// scaled desktops or when another monitor has negative coordinates.
	scale := min(float64(dpi)/96, float64(r.Right-r.Left)/1040, float64(r.Bottom-r.Top)/550)
	w, h := int32(math.Floor(1040*scale)), int32(math.Floor(550*scale))
	return panelLayout{r.fit(point{cursor.X - int32(786*scale), cursor.Y - h/2}, w, h), w, h, scale}
}
