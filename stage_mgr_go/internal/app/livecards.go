package app

import (
	"image"
	"slices"
	"strings"
	"sync"
	"syscall"
	"time"
	"unsafe"

	"github.com/e1roy/stage_manager_for_windows/internal/winapi"
)

// liveCardInterval is how often the cards ask the windows they show for a
// fresh picture. The cards themselves are the live preview: their pictures
// are taken again and again while the windows sit parked off the desktop,
// so the tilt, stacking and rounded shapes the cards draw stay as they are.
const liveCardInterval = 33 * time.Millisecond

// liveCardHeight is the height live card refreshes capture at: a card never
// draws a picture taller than its own box, and a smaller capture is much
// faster, which is what lets the cards refresh at a video-like rate.
const liveCardHeight = 320

// liveCardSem is the pool live card refreshes run in. It is wider than the
// pool full captures use so that the cards' frame rate is not held to a few
// slots, while a switch's own captures stay as gentle on apps as before.
var liveCardSem = make(chan struct{}, 8)

// liveStarted holds the App instances whose live refresh loop is running,
// so that one App starts it once however many strips it opens.
var liveStarted sync.Map

// startLiveCards begins the live card refresh loop for a. Called as a strip
// is made. Main thread.
func startLiveCards(a *App) {
	if a == nil {
		return
	}
	if _, loaded := liveStarted.LoadOrStore(a, true); loaded {
		return
	}
	after(liveCardInterval, a.liveCards)
}

// liveCards runs on the main thread for as long as Stage Manager lives.
func (a *App) liveCards() {
	if a.quitting {
		return
	}
	a.refreshLiveCards()
	after(liveCardInterval, a.liveCards)
}

// refreshLiveCards takes a card-sized picture of every window the visible
// cards show and has the strips draw again as the pictures come in. It
// pauses while a switch holds the stages, while the overview is out, or
// while a strip is out of sight: captures would only slow a flight down or
// ask apps to draw for cards nobody can see.
func (a *App) refreshLiveCards() {
	if !a.ready || a.busy() || a.quitting || fullscreenForeground() || gameRunning() {
		return
	}
	var hs []winapi.HWND
	for _, d := range a.displays {
		s := d.strip
		if s == nil || !s.visible || !s.shown || d.inOverview {
			continue
		}
		for _, g := range d.sets {
			// The stage's ghost card shows windows that are on the stage
			// already; a card landing has its picture on its way from the
			// stage and keeps it.
			if g.staged || d.landing[g.key] {
				continue
			}
			for _, w := range g.stacked() {
				hs = append(hs, w.HWND)
			}
		}
	}
	if len(hs) == 0 {
		return
	}
	a.media.refreshLiveCards(hs, a.redraw)
}

// fullscreenForeground reports whether a full-screen window, such as a game,
// covers the display it is on. Capturing parked windows then would compete
// with the game for the GPU and the desktop compositor, which can stutter the
// pointer or drop a full-screen game to the desktop, so live card refreshes
// pause while one is in front.
func fullscreenForeground() bool {
	fg := winapi.Foreground()
	if fg == 0 || !winapi.IsWindowVisible(fg) {
		return false
	}
	r := winapi.WindowRect(fg)
	m := winapi.MonitorInfo(winapi.MonitorFromWindow(fg)).Monitor
	if r.Empty() || m.Empty() {
		return false
	}
	const tol int32 = 2
	return r.Left <= m.Left+tol && r.Top <= m.Top+tol &&
		r.Right >= m.Right-tol && r.Bottom >= m.Bottom-tol
}

// gameProcNames are the game and anti-cheat processes whose presence pauses
// live card capture altogether, whether they are full screen, alt-tabbed or
// still starting: capturing parked windows while they run would compete for
// the GPU and desktop compositor.
var gameProcNames = map[string]bool{
	"valorant.exe":                 true,
	"valorant-win64-shipping.exe": true,
	"vgc.exe":                      true,
	"vgtray.exe":                   true,
}

var (
	procCreateToolhelp32Snapshot = syscall.NewLazyDLL("kernel32.dll").NewProc("CreateToolhelp32Snapshot")
	procProcess32FirstW          = syscall.NewLazyDLL("kernel32.dll").NewProc("Process32FirstW")
	procProcess32NextW           = syscall.NewLazyDLL("kernel32.dll").NewProc("Process32NextW")

	gameCheckMu      sync.Mutex
	gameCheckedAt    time.Time
	gameRunningCache bool
)

type processEntry32W struct {
	Size            uint32
	Usage           uint32
	ProcessID       uint32
	DefaultHeapID   uintptr
	ModuleID        uint32
	Threads         uint32
	ParentProcessID uint32
	PriClassBase    int32
	Flags           uint32
	ExeFile         [260]uint16
}

// gameRunning reports whether VALORANT or its anti-cheat is running. The
// process list is scanned at most once a second.
func gameRunning() bool {
	gameCheckMu.Lock()
	defer gameCheckMu.Unlock()
	if time.Since(gameCheckedAt) < time.Second {
		return gameRunningCache
	}
	gameCheckedAt = time.Now()
	gameRunningCache = scanGameProcesses()
	return gameRunningCache
}

func scanGameProcesses() bool {
	snap, _, _ := procCreateToolhelp32Snapshot.Call(0x2, 0)
	if snap == 0 || snap == ^uintptr(0) {
		return false
	}
	defer syscall.CloseHandle(syscall.Handle(snap))
	var e processEntry32W
	e.Size = uint32(unsafe.Sizeof(e))
	for ok, _, _ := procProcess32FirstW.Call(snap, uintptr(unsafe.Pointer(&e))); ok != 0; ok, _, _ = procProcess32NextW.Call(snap, uintptr(unsafe.Pointer(&e))) {
		if gameProcNames[strings.ToLower(syscall.UTF16ToString(e.ExeFile[:]))] {
			return true
		}
	}
	return false
}

// liveShot is a card-sized picture on its way to the main thread.
type liveShot struct {
	h   winapi.HWND
	img *image.RGBA
}

// refreshLiveCards asks each window for a fresh card-sized picture without
// touching the full-size pictures flights use. It never asks a window already
// being captured nor one whose app hangs.
func (m *media) refreshLiveCards(hs []winapi.HWND, done func()) {
	hs = slices.DeleteFunc(slices.Clone(hs), func(h winapi.HWND) bool { return m.pending[h] || winapi.IsHung(h) })
	if len(hs) == 0 {
		if done != nil {
			done()
		}
		return
	}
	shoot := m.shoot
	var mu sync.Mutex
	var got []liveShot
	var wg sync.WaitGroup
	for _, h := range hs {
		m.pending[h] = true
		m.tried[h] = time.Now()
		wg.Add(1)
		go func(h winapi.HWND) {
			defer wg.Done()
			liveCardSem <- struct{}{}
			img := shoot(h, liveCardHeight)
			<-liveCardSem
			mu.Lock()
			got = append(got, liveShot{h, img})
			mu.Unlock()
		}(h)
	}
	drain := func() []liveShot {
		mu.Lock()
		defer mu.Unlock()
		out := got
		got = nil
		return out
	}
	finished := make(chan struct{})
	go func() { wg.Wait(); close(finished) }()
	go func() {
		select {
		case <-finished:
		case <-time.After(1200 * time.Millisecond):
		}
		first := drain()
		post(func() {
			m.takeLive(first)
			if done != nil {
				done()
			}
		})
		<-finished
		if late := drain(); len(late) > 0 {
			post(func() { m.takeLive(late) })
		}
	}()
}

// takeLive keeps the fresh card pictures as bitmaps. Main thread.
func (m *media) takeLive(shots []liveShot) {
	for _, s := range shots {
		delete(m.pending, s.h)
		if s.img == nil {
			continue
		}
		st := m.stills[s.h]
		if st == nil {
			st = &still{}
			m.stills[s.h] = st
		}
		// Only the card's picture is replaced; the flight's stays, and
		// stays shared with the card only when it was the card's size.
		if st.fly == st.card {
			put(&st.card, s.img)
			st.fly = st.card
		} else {
			put(&st.card, s.img)
		}
		st.at = time.Now()
	}
}
