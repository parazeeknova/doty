(() => {
  const { classes: Cc, interfaces: Ci } = Components;
  const observers = Cc["@mozilla.org/observer-service;1"].getService(
    Ci.nsIObserverService,
  );
  const io = Cc["@mozilla.org/network/io-service;1"].getService(
    Ci.nsIIOService,
  );
  const sites = ["wallhaven.cc", "www.wallhaven.cc", "whvn.cc", "www.whvn.cc"];

  function httpsURI(spec) {
    if (!spec) {
      return null;
    }
    try {
      const uri = io.newURI(spec);
      return uri.schemeIs("https") && uri.port === -1 ? uri : null;
    } catch {
      return null;
    }
  }

  function pageID(uri) {
    if (!uri || !sites.includes(uri.host)) {
      return null;
    }
    const path = uri.QueryInterface(Ci.nsIURL).filePath;
    const prefix = uri.host.endsWith("wallhaven.cc") ? "w/" : "(?:w/)?";
    return path.match(new RegExp(`^/${prefix}([a-z0-9]{6})/?$`))?.[1];
  }

  function imageID(uri) {
    if (!uri || !["w.wallhaven.cc", "th.wallhaven.cc"].includes(uri.host)) {
      return null;
    }
    const path = uri.QueryInterface(Ci.nsIURL).filePath;
    const match =
      uri.host === "w.wallhaven.cc"
        ? path.match(
            /^\/full\/([a-z0-9]{2})\/wallhaven-([a-z0-9]{6})\.(?:jpe?g|png|webp)$/,
          )
        : path.match(
            /^\/(?:lg|orig|small)\/([a-z0-9]{2})\/([a-z0-9]{6})\.(?:jpe?g|png|webp)$/,
          );
    return match?.[2].startsWith(match[1]) ? match[2] : null;
  }

  function enqueue(id, title) {
    const executable = Cc["@mozilla.org/file/local;1"].createInstance(
      Ci.nsIFile,
    );
    executable.initWithPath("/run/current-system/sw/bin/wallpaper-stash");
    const process = Cc["@mozilla.org/process/util;1"].createInstance(
      Ci.nsIProcess,
    );
    process.init(executable);
    const args = ["add-wallhaven", id];
    if (title) {
      args.push(title.slice(0, 240));
    }
    process.runwAsync(args, args.length);
  }

  observers.addObserver((subject) => {
    const { menu, tab, onImage, srcUrl, linkUrl, pageUrl, frameUrl } =
      subject.wrappedJSObject;
    if (menu.id !== "contentAreaContextMenu" || !onImage) {
      return;
    }
    const page = httpsURI(frameUrl || pageUrl);
    const link = sites.includes(page?.host) ? httpsURI(linkUrl) : null;
    const id = imageID(httpsURI(srcUrl)) || pageID(link) || imageID(link);
    if (!id) {
      return;
    }
    const title =
      pageID(httpsURI(pageUrl)) === id
        ? tab?.linkedBrowser?.contentTitle
        : null;
    const item = menu.ownerDocument.createXULElement("menuitem");
    item.setAttribute("label", "Add to Stash");
    item.addEventListener("command", () => enqueue(id, title));
    const save = menu.querySelector("#context-saveimage");
    if (save) {
      save.after(item);
    } else {
      menu.append(item);
    }
    function removeItem(event) {
      if (event.target === menu) {
        item.remove();
        menu.removeEventListener("popuphidden", removeItem);
      }
    }
    menu.addEventListener("popuphidden", removeItem);
  }, "on-build-contextmenu");
})();
