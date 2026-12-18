(() => {
  // Site light / dark paper theme toggle
  const root = document.documentElement;
  const themeToggle = document.getElementById('site-theme-toggle');
  const savedTheme = localStorage.getItem('vellum-site-theme');
  if (savedTheme === 'dark') {
    root.setAttribute('data-site-theme', 'dark');
    if (themeToggle) themeToggle.textContent = 'Paper Mode';
  }

  themeToggle?.addEventListener('click', () => {
    const isDark = root.getAttribute('data-site-theme') === 'dark';
    if (isDark) {
      root.removeAttribute('data-site-theme');
      localStorage.setItem('vellum-site-theme', 'light');
      themeToggle.textContent = 'Night Mode';
    } else {
      root.setAttribute('data-site-theme', 'dark');
      localStorage.setItem('vellum-site-theme', 'dark');
      themeToggle.textContent = 'Paper Mode';
    }
  });

  // Realistic interactive Vellum phone replica state
  const viewport = document.getElementById('vellum-viewport');
  const libScreen = document.getElementById('v-screen-library');
  const readerScreen = document.getElementById('v-screen-reader');
  const xrayScreen = document.getElementById('v-screen-xray');
  const controlsPill = document.getElementById('v-controls-pill');
  const caption = document.getElementById('preview-caption');
  const readerBody = document.getElementById('v-reader-body');

  const captions = {
    reader: 'Tap ( ••• ) below the prose anytime to summon Vellum’s HUD & Typography studio',
    library: 'Library — custom shelves, Currently Reading grid, and unified View & Sort menu',
    hud: 'Floating Reader HUD — TOC, in-book search, Reflow Studio, and X-Ray Source Peek',
    typography: 'Typography Sheet — Paper, Sepia, Dark & OLED themes, 10 fonts, and turn modes',
    xray: 'X-Ray Source Peek — inspect the exact origin PDF page with an inverted spotlight',
  };

  function setMode(mode) {
    document.querySelectorAll('[data-vellum-mode]').forEach((b) =>
      b.classList.toggle('active', b.getAttribute('data-vellum-mode') === mode)
    );
    if (caption && captions[mode]) caption.textContent = captions[mode];

    libScreen?.classList.remove('active');
    readerScreen?.classList.remove('active', 'hud-open', 'typo-open');
    xrayScreen?.classList.remove('active');

    if (mode === 'library') {
      libScreen?.classList.add('active');
      return;
    }
    if (mode === 'xray') {
      xrayScreen?.classList.add('active');
      return;
    }

    readerScreen?.classList.add('active');
    if (mode === 'hud') {
      readerScreen?.classList.add('hud-open');
    } else if (mode === 'typography') {
      readerScreen?.classList.add('hud-open', 'typo-open');
    }

    if (controlsPill) {
      const open = mode === 'hud' || mode === 'typography';
      controlsPill.textContent = open ? '✕' : '•••';
      controlsPill.classList.toggle('open', open);
    }
  }

  document.querySelectorAll('[data-vellum-mode]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const m = btn.getAttribute('data-vellum-mode');
      if (m) setMode(m);
    });
  });

  // In-app interactive taps inside the phone screen itself
  controlsPill?.addEventListener('click', () => {
    const isOpen = readerScreen?.classList.contains('hud-open');
    setMode(isOpen ? 'reader' : 'hud');
  });

  document.getElementById('v-open-typo-btn')?.addEventListener('click', () => {
    setMode('typography');
  });

  document.getElementById('v-open-xray-btn')?.addEventListener('click', () => {
    setMode('xray');
  });

  document.getElementById('v-close-xray-btn')?.addEventListener('click', () => {
    setMode('reader');
  });

  document.getElementById('v-back-lib-btn')?.addEventListener('click', () => {
    setMode('library');
  });

  document.querySelectorAll('.v-book-card').forEach((card) => {
    card.addEventListener('click', () => setMode('reader'));
  });

  document.getElementById('v-xray-invert-btn')?.addEventListener('click', () => {
    xrayScreen?.classList.toggle('daylight');
  });

  // Live theme swatches inside Typography sheet
  document.querySelectorAll('[data-vtheme-pick]').forEach((sw) => {
    sw.addEventListener('click', () => {
      const theme = sw.getAttribute('data-vtheme-pick');
      if (viewport && theme) viewport.setAttribute('data-vtheme', theme);
      document.querySelectorAll('[data-vtheme-pick]').forEach((s) =>
        s.classList.toggle('active', s === sw)
      );
    });
  });

  // Live font chips inside Typography sheet
  document.querySelectorAll('[data-vfont-pick]').forEach((chip) => {
    chip.addEventListener('click', () => {
      const font = chip.getAttribute('data-vfont-pick');
      if (readerBody && font) readerBody.setAttribute('data-vfont', font);
      document.querySelectorAll('[data-vfont-pick]').forEach((c) =>
        c.classList.toggle('active', c === chip)
      );
    });
  });

  // Open-source guide tabs
  document.querySelectorAll('.guide-tab').forEach((tab) => {
    tab.addEventListener('click', () => {
      const targetId = tab.getAttribute('data-panel');
      document.querySelectorAll('.guide-tab').forEach((t) =>
        t.classList.toggle('active', t === tab)
      );
      document.querySelectorAll('.guide-panel').forEach((p) =>
        p.classList.toggle('active', p.id === targetId)
      );
    });
  });

  // Clipboard copy buttons for shell commands
  document.querySelectorAll('.copy-btn').forEach((btn) => {
    btn.addEventListener('click', async () => {
      const code = btn.parentElement?.querySelector('pre')?.textContent ?? '';
      try {
        await navigator.clipboard.writeText(code.trim());
        const prev = btn.textContent;
        btn.textContent = 'Copied';
        setTimeout(() => {
          btn.textContent = prev;
        }, 1600);
      } catch {
        btn.textContent = 'Select & Copy';
      }
    });
  });
})();
