// VM deployment overlay, added to the dashboard by build-simulation-deb.sh.
// In Docker every tool is a port on the same host. Here each tool is its own
// machine, which the viewer's browser may or may not be able to reach.
//
// Loaded at the end of <body>, so the functions replaced here are in place
// before the page's own load handler starts polling.
(function () {
  const TOOLS = ['attacker', 'defender', 'caldera', 'wazuh'];

  // The lab's fixed addresses. /etc/grfics/dashboard-links.json overrides
  // them; an empty address there hides the tool.
  const links = {
    attacker: 'http://192.168.90.6:6080/',
    defender: 'http://192.168.95.5:6080/',
    caldera:  'http://192.168.90.250:8888/',
    wazuh:    'http://192.168.90.20:5601/'
  };

  function buttons(tool) {
    return document.querySelectorAll(`button[onclick="openTool('${tool}')"]`);
  }

  function applySettings(settings) {
    for (const tool of TOOLS) {
      const url = settings[tool];
      if (url === undefined) continue;
      if (url === '' || url === null) {
        links[tool] = null;
        buttons(tool).forEach(b => { b.style.display = 'none'; });
      } else if (/^https?:\/\//.test(url)) {
        links[tool] = url;
      } else {
        console.warn(`dashboard-links.json: ignoring ${tool}, not an http(s) address`);
      }
    }
    if (TOOLS.every(tool => !links[tool])) {
      document.querySelectorAll('.section-title').forEach(t => {
        if (t.textContent.trim() === 'Connect') t.style.display = 'none';
      });
    }
  }

  const settingsLoaded = fetch('/dashboard-links.json', { cache: 'no-store' })
    .then(res => {
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      return res.json();
    })
    .then(applySettings)
    .catch(err => console.warn('dashboard-links.json not used:', err));

  window.getToolUrl = tool => links[tool];

  window.openTool = function (tool) {
    if (links[tool]) window.open(links[tool], '_blank', 'noopener,noreferrer');
  };

  const pagePollOnce = window.pollOnce;
  window.pollOnce = async function () {
    await settingsLoaded;
    return pagePollOnce();
  };

  // A tool that can't be reached is normal here and may stay that way, so it
  // doesn't call for the faster polling.
  window.anyUnstable = () => TOOLS.some(tool => links[tool] && toolState[tool].current === null);

  const pageSetToolStatus = window.setToolStatus;
  window.setToolStatus = function (tool, ok, text) {
    if (!links[tool]) return;
    const unreachable = ok === false;
    pageSetToolStatus(tool, unreachable ? null : ok,
                      unreachable ? 'Not reachable from here' : text);
    buttons(tool).forEach(b => {
      b.disabled = unreachable;
      b.style.opacity = unreachable ? '0.45' : '';
      b.style.cursor = unreachable ? 'not-allowed' : '';
      b.title = unreachable
        ? `${links[tool]} is not reachable from this browser. Open the VM's console instead.`
        : '';
    });
  };

  // Only this machine's version is known; the page would list the rest as
  // "not found" and suggest Docker commands.
  const pageOpenAbout = window.openAbout;
  window.openAbout = function () {
    if (_versionsData) {
      _versionsData.containers = _versionsData.containers.filter(c => c.name === 'simulation');
    }
    pageOpenAbout();
  };
  document.getElementById('aboutDockerWarning').textContent =
    'Other machines have their own versions: run "dpkg -l | grep grfics" on each.';
})();
