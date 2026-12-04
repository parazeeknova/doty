(() => {
  const { classes: Cc, interfaces: Ci } = Components;
  const observers = Cc["@mozilla.org/observer-service;1"].getService(
    Ci.nsIObserverService,
  );
  const io = Cc["@mozilla.org/network/io-service;1"].getService(
    Ci.nsIIOService,
  );
  const sites = ["wallhaven.cc", "www.wallhaven.cc", "whvn.cc", "www.whvn.cc"];

  function parseURI(spec) {
    if (!spec) {
      return null;
    }
    try {
      return io.newURI(spec);
    } catch {
      return null;
    }
  }

  function httpsURI(spec) {
    const uri = parseURI(spec);
    return uri?.schemeIs("https") && uri.port === -1 ? uri : null;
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

  function enqueueWallhaven(id, title) {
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

  const imageTypes = new Map([
    ["image/jpeg", "jpg"],
    ["image/png", "png"],
    ["image/apng", "png"],
    ["image/webp", "webp"],
    ["image/avif", "avif"],
    ["image/gif", "gif"],
    ["image/bmp", "bmp"],
    ["image/tiff", "tiff"],
    ["image/heic", "heic"],
    ["image/heif", "heic"],
    ["image/jxl", "jxl"],
  ]);
  const imageLimit = 256 * 1024 * 1024;
  const isWebURI = (uri) => uri?.schemeIs("http") || uri?.schemeIs("https");

  function isImageURI(uri) {
    return (
      isWebURI(uri) ||
      uri?.schemeIs("blob") ||
      (uri?.schemeIs("data") && uri.spec.startsWith("data:image/"))
    );
  }

  function directImageLink(spec) {
    const uri = parseURI(spec);
    return isWebURI(uri) &&
      /\.(?:jpe?g|png|apng|webp|avif|gif|bmp|tiff?|heic|heif|jxl)$/i.test(
        uri.QueryInterface(Ci.nsIURL).filePath,
      )
      ? uri
      : null;
  }

  async function downloadImage(win, uri, target, context, useLinkReferrer) {
    const { Downloads } = ChromeUtils.importESModule(
      "resource://gre/modules/Downloads.sys.mjs",
    );
    const { linkReferrerInfo, referrerInfo, ...source } = context;
    const download = await Downloads.createDownload({
      source: {
        ...source,
        url: uri.spec,
        referrerInfo: useLinkReferrer
          ? (linkReferrerInfo ?? referrerInfo)
          : referrerInfo,
        allowHttpStatus: (_, status) => status >= 200 && status < 300,
      },
      target,
    });
    // The completed file moves to Stash, so the temporary path has no download history entry.
    download.saver.alreadyAddedToHistory = true;
    download.onchange = () => {
      if (
        !download.stopped &&
        (download.totalBytes > imageLimit || download.currentBytes > imageLimit)
      ) {
        download.cancel().catch((error) => win.console.error(error));
      }
    };
    await download.start();
    const extension = imageTypes.get(download.contentType);
    const { size } = await win.IOUtils.stat(target);
    if (!extension || !size || size > imageLimit) {
      throw new Error(
        "The server did not return a supported image within the Stash size limit.",
      );
    }
    return extension;
  }

  async function enqueueImage(win, image, link) {
    const { IOUtils, PathUtils, gContextMenu } = win;
    // Zen clears the context-menu data as soon as the popup closes.
    const data = gContextMenu?.contentData;
    const browser = gContextMenu?.browser;
    const context = {
      loadingPrincipal: gContextMenu?.principal,
      isPrivate: browser?.browsingContext?.usePrivateBrowsing ?? false,
      userContextId: Number(browser?.getAttribute("usercontextid")) || 0,
      referrerInfo: data?.referrerInfo,
      linkReferrerInfo: data?.linkReferrerInfo,
      cookieJarSettings: data?.cookieJarSettings,
    };
    const env = Cc["@mozilla.org/process/environment;1"].getService(
      Ci.nsIEnvironment,
    );
    const directories = Cc["@mozilla.org/file/directory_service;1"].getService(
      Ci.nsIProperties,
    );
    const inbox =
      env.get("WALLPAPER_STASH_INPUT") ||
      PathUtils.join(
        directories.get("Home", Ci.nsIFile).path,
        "Downloads",
        "Input",
      );
    await IOUtils.makeDirectory(inbox, {
      createAncestors: true,
      permissions: 0o700,
    });
    const staging = await IOUtils.createUniqueDirectory(
      inbox,
      ".zen-stash",
      0o700,
    );
    const target = PathUtils.join(staging, "image");
    let source = link ?? image;
    try {
      let extension;
      try {
        extension = await downloadImage(win, source, target, context, !!link);
      } catch (error) {
        if (!link || link.equals(image)) {
          throw error;
        }
        source = image;
        await IOUtils.remove(target, { ignoreAbsent: true });
        extension = await downloadImage(win, source, target, context, false);
      }
      const basename = isWebURI(source)
        ? source.QueryInterface(Ci.nsIURL).fileBaseName
        : "";
      const stem =
        basename.replace(/[^a-z0-9_-]+/gi, "_").slice(0, 80) || "image";
      await IOUtils.setPermissions(target, 0o600);
      for (let version = 1; ; version++) {
        const suffix = version === 1 ? "" : `_${version}`;
        const destination = PathUtils.join(
          inbox,
          `${stem}${suffix}.${extension}`,
        );
        try {
          await IOUtils.move(target, destination, { noOverwrite: true });
          break;
        } catch (error) {
          if (!(await IOUtils.exists(destination))) {
            throw error;
          }
        }
      }
    } finally {
      await IOUtils.remove(staging, { recursive: true, ignoreAbsent: true });
    }
  }

  function reportFailure(win, error) {
    win.console.error("Add to Stash", error);
    const alert = Cc["@mozilla.org/alert-notification;1"].createInstance(
      Ci.nsIAlertNotification,
    );
    alert.init(
      "wallpaper-stash",
      "",
      "Could not add image to Stash",
      error.message,
    );
    Cc["@mozilla.org/alerts-service;1"]
      .getService(Ci.nsIAlertsService)
      .showAlert(alert);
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
    const image = parseURI(srcUrl);
    if (!id && !isImageURI(image)) {
      return;
    }
    const title =
      id && pageID(httpsURI(pageUrl)) === id
        ? tab?.linkedBrowser?.contentTitle
        : null;
    const item = menu.ownerDocument.createXULElement("menuitem");
    item.setAttribute("label", "Add to Stash");
    item.addEventListener("command", async () => {
      const win = menu.documentGlobal;
      try {
        if (id) {
          enqueueWallhaven(id, title);
        } else {
          await enqueueImage(win, image, directImageLink(linkUrl));
        }
      } catch (error) {
        reportFailure(win, error);
      }
    });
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
