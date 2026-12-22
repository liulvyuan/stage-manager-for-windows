package app

import (
	"math"
	"time"

	"github.com/e1roy/stage_manager_for_windows/internal/winapi"
	"github.com/egoist/mygo"
	"github.com/egoist/mygo/ui"
)

// Geometry of the live preview that shows beside the strip while the pointer
// rests on a card, in DIPs. The window is larger than the panel it draws:
// the margin around the panel holds its shadow, so the shadow is not cut off
// at the window's edge. The panel is 1.5x the 500x350 preview it grew from.
const (
	previewPanelW = float32(750)
	previewPanelH = float32(525)
	previewShadow = float32(30)
	previewTotalW = previewPanelW + 2*previewShadow
	previewTotalH = previewPanelH + 2*previewShadow
	previewRadius = float32(18)
	previewHeader = float32(56)
	previewInset  = float32(12)
	previewGap    = float32(14)
	// previewDwell is how long the pointer rests on a card before its
	// preview comes in: moving across the strip to another card does not
	// flash every card's preview on the way.
	previewDwell = 120 * time.Millisecond
)

var (
	previewBG    = ui.RGBA(18, 18, 22, 0.94)
	previewEdge  = ui.RGBA(255, 255, 255, 0.16)
	previewMuted = ui.RGBA(255, 255, 255, 0.62)
	previewWell  = ui.RGBA(0, 0, 0, 0.38)
	previewWhite = ui.RGB(255, 255, 255)
	previewLive  = ui.RGB(74, 222, 128)
)

// previewTarget is what a card's hover asks to preview: the front window of
// the card's apps, and the card's place in the strip, in DIPs.
type previewTarget struct {
	key   string
	h     winapi.HWND
	app   string
	title string
	icon  *ui.Bitmap
	box   ui.Rect
}

// cardPreview is the live picture of a hovered card's front window, shown
// beside the strip. It is a DWM thumbnail, drawn by DWM from the window
// itself: it stays current while the app is parked off the desktop, costs
// the app no redraws, and works for windows PrintWindow cannot capture.
// The preview never takes the pointer or the keyboard: it is a picture,
// not a window to interact with.
type cardPreview struct {
	s    *strip
	win  *mygo.Window
	hwnd winapi.HWND

	// want is the card under the pointer from the strip's layout; poll finds
	// it again on every tick.
	want previewTarget

	// holdKey and holdH are the card whose dwell is running, since holdAt.
	holdKey string
	holdH   winapi.HWND
	holdAt  time.Time

	visible bool
	active  previewTarget
	card    ui.Rect     // its card's box in the strip, in DIPs
	rect    winapi.Rect // where the preview window is, in screen pixels
	scale   float64

	// thumb is DWM's picture of active.h, placed at tDest in the preview's
	// client area, cropped from tSrc of the window.
	thumb        winapi.Thumbnail
	thumbOK      bool
	thumbSrc     winapi.HWND
	thumbVisible bool
	tDest, tSrc  winapi.Rect
}

func (p *cardPreview) init(s *strip) {
	p.s = s
	p.win = mygo.NewFlyout(mygo.FlyoutOptions{
		Tray: s.a.tray, Hidden: true, Width: int(previewTotalW), Height: int(previewTotalH),
		Content: ui.View(p.view),
	})
	p.hwnd = winapi.HWND(p.win.NativeHandle())
	p.win.OnClose(func(e *mygo.CloseEvent) {
		if !s.a.quitting {
			e.PreventDefault()
		}
	})
	// Layered from the start, as the strip is, so that clicks pass through
	// it. No taskbar button, no activation and no place in Alt+Tab: the
	// shell and Stage Manager both skip it as an overlay.
	winapi.SetLayered(p.hwnd)
	winapi.SetExStyleBits(p.hwnd, winapi.WsExToolWindow|winapi.WsExNoActivate|winapi.WsExTransparent, 0)
	winapi.SetTransitionsDisabled(p.hwnd, true)
}

// track finds the card under the pointer from the strip's layout, as the
// view laid its cards out: the front window of that card is what the
// preview shows. The stage's own ghost has its windows on the stage already,
// and a card being dragged is no longer a card to preview.
func (p *cardPreview) track(cur winapi.Point) {
	p.want = previewTarget{}
	s := p.s
	d := s.d
	if !s.visible || !s.shown || d.inOverview || s.dragging || s.a.cardDrag != nil ||
		s.a.busy() || s.a.quitting || !s.over(cur) {
		return
	}
	x, y := s.toLocal(cur)
	for i, g := range d.sets {
		if i >= len(d.layout.cards) {
			break
		}
		box := d.layout.cards[i]
		if g.staged || d.landing[g.key] || !inside(box, x, y, 0) {
			continue
		}
		w := g.front()
		if w.HWND == 0 {
			return
		}
		name := g.apps[0].label()
		for _, app := range g.apps {
			for _, aw := range app.windows {
				if aw.HWND == w.HWND {
					name = app.label()
				}
			}
		}
		p.want = previewTarget{
			key: g.key, h: w.HWND, app: name, title: w.Title,
			icon: s.a.media.cachedIcon(w), box: box,
		}
		return
	}
}

// poll shows, moves and hides the preview as the pointer rests on a card
// and leaves it. Main thread, from the strip's pointer poll.
func (p *cardPreview) poll(cur winapi.Point, now time.Time) {
	if p.win == nil {
		return
	}
	s := p.s
	p.track(cur)
	valid := p.want.h != 0 && s.visible && s.shown && !s.d.inOverview &&
		!s.a.quitting && !s.a.busy() && !s.dragging && s.a.cardDrag == nil &&
		winapi.IsWindow(p.want.h)
	if !valid {
		p.holdKey, p.holdH = "", 0
		p.hide()
		return
	}
	if p.holdKey != p.want.key || p.holdH != p.want.h {
		p.holdKey, p.holdH, p.holdAt = p.want.key, p.want.h, now
	}
	if p.visible && p.active.h != p.want.h {
		// The pointer is on another card: the old preview goes first, and
		// the new one waits its dwell.
		p.hide()
		p.holdAt = now
	}
	if !p.visible {
		if now.Sub(p.holdAt) < previewDwell || !p.show(p.want) {
			return
		}
	}
	p.card = p.want.box
	if p.active.key != p.want.key || p.active.app != p.want.app || p.active.title != p.want.title || p.active.icon != p.want.icon {
		p.active.key, p.active.app, p.active.title, p.active.icon = p.want.key, p.want.app, p.want.title, p.want.icon
		p.win.Invalidate()
	}
	p.place()
	p.syncThumb()
}

// show brings the preview in for t. It reports whether the preview now
// shows; a window DWM will not draw still shows the panel with its still
// or icon, so this is true whenever t names a window.
func (p *cardPreview) show(t previewTarget) bool {
	if t.h == 0 || p.win == nil || p.hwnd == 0 {
		return false
	}
	if p.thumbOK && p.thumbSrc != t.h {
		p.thumb.Unregister()
		p.thumbOK, p.thumbVisible = false, false
	}
	p.active = t
	p.card = t.box
	p.win.Invalidate()
	p.place()
	if !p.visible {
		p.win.ShowInactive()
		p.visible = true
	}
	p.place()
	if !p.thumbOK || p.thumbSrc != t.h {
		if th, ok := winapi.RegisterThumbnail(p.hwnd, t.h); ok {
			p.thumb, p.thumbOK, p.thumbSrc = th, true, t.h
			debugf("preview: live thumbnail of %x for %q", t.h, t.title)
		} else {
			debugf("preview: no thumbnail of %x", t.h)
		}
	}
	p.syncThumb()
	p.win.Invalidate()
	return true
}

func (p *cardPreview) hide() {
	if p.win == nil {
		return
	}
	if p.thumbOK {
		p.thumb.Unregister()
		p.thumbOK, p.thumbVisible, p.thumbSrc = false, false, 0
	}
	if p.visible {
		p.win.Hide()
		p.visible = false
	}
	p.active = previewTarget{}
}

// thumbArea is where the picture may show, in DIPs of the preview window:
// below the header, inset from the panel's sides and bottom.
func (p *cardPreview) thumbArea() ui.Rect {
	return ui.Rect{
		X: previewShadow + previewInset,
		Y: previewShadow + previewHeader,
		W: previewPanelW - 2*previewInset,
		H: previewPanelH - previewHeader - previewInset,
	}
}

// place puts the preview beside the strip, alongside its card, clear of the
// display's work area: right of a strip on the left, left of one on the
// right. Coordinates are physical pixels.
func (p *cardPreview) place() {
	s := p.s
	if p.hwnd == 0 || s.rect.Empty() || s.scale <= 0 {
		return
	}
	sc := s.scale
	p.scale = sc
	w := int32(math.Round(float64(previewTotalW) * sc))
	h := int32(math.Round(float64(previewTotalH) * sc))
	card := s.toPixels(p.card)
	gap := int32(math.Round(float64(previewGap) * sc))
	shade := int32(math.Round(float64(previewShadow) * sc))
	x := s.rect.Right + gap - shade
	if s.right() {
		x = s.rect.Left - gap - w + shade
	}
	y := card.Top + card.H()/2 - h/2
	work := s.d.mon.Work
	edge := int32(math.Round(8 * sc))
	if x < work.Left+edge {
		x = work.Left + edge
	}
	if x+w > work.Right-edge {
		x = work.Right - edge - w
	}
	if y < work.Top+edge {
		y = work.Top + edge
	}
	if y+h > work.Bottom-edge {
		y = work.Bottom - edge - h
	}
	r := winapi.Rect{Left: x, Top: y, Right: x + w, Bottom: y + h}
	if r == p.rect {
		return
	}
	p.rect = r
	winapi.SetWindowPos(p.hwnd, winapi.HwndTopmost, x, y, w, h, winapi.SwpNoActivate)
}

// syncThumb keeps DWM's picture fitted in the panel and cropped to the
// window's visible frame, without its see-through resize borders.
func (p *cardPreview) syncThumb() {
	if !p.thumbOK || !p.visible || p.thumbSrc != p.active.h {
		return
	}
	h := p.active.h
	frame, win := winapi.FrameBounds(h), winapi.WindowRect(h)
	if frame.Empty() || win.Empty() || frame.W() <= 0 || frame.H() <= 0 {
		if p.thumbVisible {
			p.thumb.Hide()
			p.thumbVisible = false
		}
		return
	}
	// Fill the whole well, cropping what does not fit: the picture has no
	// letterbox bars beside or above it.
	area := p.thumbArea()
	ar := float64(area.W) / float64(max(area.H, 1))
	fw, fh := float64(frame.W()), float64(frame.H())
	cl, ct, cr, cb := 0.0, 0.0, fw, fh
	if fw/fh > ar {
		cw := fh * ar
		cl, cr = (fw-cw)/2, (fw+cw)/2
	} else {
		ch := fw / ar
		ct, cb = (fh-ch)/2, (fh+ch)/2
	}
	px := func(v float32) int32 { return int32(math.Round(float64(v) * p.scale)) }
	dest := winapi.Rect{Left: px(area.X), Top: px(area.Y), Right: px(area.X + area.W), Bottom: px(area.Y + area.H)}
	rnd := func(v float64) int32 { return int32(math.Round(v)) }
	src := winapi.Rect{
		Left: int32(frame.Left-win.Left) + rnd(cl), Top: int32(frame.Top-win.Top) + rnd(ct),
		Right: int32(frame.Left-win.Left) + rnd(cr), Bottom: int32(frame.Top-win.Top) + rnd(cb),
	}
	if p.thumbVisible && dest == p.tDest && src == p.tSrc {
		return
	}
	p.thumb.Show(dest, src, 1)
	p.tDest, p.tSrc, p.thumbVisible = dest, src, true
}

// view draws the preview's panel: the header with the app, the window's
// title and the live badge, and the well the DWM picture fills. Where DWM
// has no picture, the still the window last left (or the app's icon) shows
// in its place.
func (p *cardPreview) view(c *ui.Context) {
	c.Root().Background(ui.Transparent)
	panel := ui.Box(c.Key("panel")).Absolute().Left(previewShadow).Top(previewShadow).Size(previewPanelW, previewPanelH).
		Radius(previewRadius).Background(previewBG).Border(1, previewEdge).
		Shadow(0, 12, 30, 0, ui.RGBA(0, 0, 0, 0.5))
	area := p.thumbArea()
	local := ui.Rect{X: area.X - previewShadow, Y: area.Y - previewShadow, W: area.W, H: area.H}
	panel.Children(func() {
		ui.Box(c.Key("well")).Absolute().Left(local.X).Top(local.Y).Size(local.W, local.H).
			Radius(10).Background(previewWell)
		if p.active.icon != nil {
			ui.Image(c.Key("icon"), p.active.icon).Absolute().Left(16).Top(15).Size(26, 26)
		}
		textX := float32(52)
		ui.Text(c.Key("app"), p.active.app).FontSize(14).Bold().TextColor(previewWhite).MaxLines(1).
			MaxWidth(previewPanelW - textX - 150).Absolute().Left(textX).Top(8)
		title := p.active.title
		if title == "" {
			title = p.active.app
		}
		ui.Text(c.Key("title"), title).FontSize(12).TextColor(previewMuted).MaxLines(1).
			MaxWidth(previewPanelW - textX - 150).Absolute().Left(textX).Top(29)
		if p.thumbOK {
			ui.Row(c.Key("live")).Absolute().Right(18).Top(19).Height(20).AlignItems(ui.Center).Gap(7).Children(func() {
				ui.Box(c).Size(8, 8).Radius(4).Background(previewLive)
				ui.Text(c, "LIVE").FontSize(12).TextColor(previewMuted).MaxLines(1)
			})
		}
		if !p.thumbOK {
			// What shows where DWM would draw its picture: the window's
			// last still, else the app's icon.
			if st := p.s.a.media.still(p.active.h); st != nil && st.card != nil {
				if bw, bh := st.card.Size(); bw > 0 && bh > 0 {
					f := fitIn(local, float64(bw)/float64(bh))
					ui.Image(c, st.card).Absolute().Left(f.X).Top(f.Y).Size(f.W, f.H).Fit(ui.FillBox).Radius(8)
				}
			} else if p.active.icon != nil {
				sz := float32(108)
				ui.Image(c.Key("bigicon"), p.active.icon).Absolute().
					Left(local.X+(local.W-sz)/2).Top(local.Y+(local.H-sz)/2).Size(sz, sz).Opacity(0.7)
			}
		}
	})
}

// close lets go of the preview window as its strip closes.
func (p *cardPreview) close() {
	p.hide()
	if p.win != nil {
		p.win.Destroy()
		p.win = nil
		p.hwnd = 0
	}
}
