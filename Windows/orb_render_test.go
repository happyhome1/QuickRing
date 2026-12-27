package main

import (
	"image"
	"image/color"
	"image/draw"
	"image/png"
	"os"
	"testing"
)

func orbImage(f orbFrame) *image.RGBA {
	n := int(f.side)
	img := image.NewRGBA(image.Rect(0, 0, n, n))
	data := orbPixels(f)
	for i := 0; i < len(data); i += 4 {
		img.Pix[i], img.Pix[i+1], img.Pix[i+2], img.Pix[i+3] = data[i+2], data[i+1], data[i], data[i+3]
	}
	return img
}
func TestOrbRaster(t *testing.T) {
	for _, dpi := range []int32{96, 120, 144, 192, 288} {
		for _, size := range []string{"small", "standard", "large"} {
			n := orbSide(size, dpi)
			if n >= 72*dpi/96 {
				t.Fatal("old footprint")
			}
			for _, count := range []int{0, 1, 12, 100} {
				b := orbPixels(orbFrame{n, count, count > 0, count > 1, false})
				if len(b) != int(n*n*4) || b[3] != 0 || b[len(b)-1] != 0 {
					t.Fatal("hard edge")
				}
				for i := 0; i < len(b); i += 4 {
					if max(b[i], b[i+1], b[i+2]) > b[i+3] {
						t.Fatal("unpremultiplied color")
					}
				}
			}
		}
	}
}
func TestOrbPreview(t *testing.T) {
	path := os.Getenv("QUICKRING_ORB_PREVIEW")
	if path == "" {
		t.Skip("optional synthetic preview")
	}
	img := image.NewRGBA(image.Rect(0, 0, 720, 288))
	for i, night := range []bool{false, true} {
		bg := color.RGBA{224, 232, 246, 255}
		if night {
			bg = color.RGBA{22, 29, 48, 255}
		}
		draw.Draw(img, image.Rect(0, i*144, 720, (i+1)*144), image.NewUniform(bg), image.Point{}, draw.Src)
		for j, count := range []int{0, 3, 8, 12, 69, 100} {
			g := orbImage(orbFrame{104, count, j == 2 || j == 3, night, false})
			draw.Draw(img, g.Bounds().Add(image.Pt(8+120*j, 21+144*i)), g, image.Point{}, draw.Over)
		}
	}
	f, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if err := png.Encode(f, img); err != nil {
		t.Fatal(err)
	}
}
func BenchmarkOrbUpdate(b *testing.B) {
	b.ReportAllocs()
	for b.Loop() {
		orbPixels(orbFrame{78, 12, true, false, false})
	}
}
