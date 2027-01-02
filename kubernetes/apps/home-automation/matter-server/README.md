# matter-server

Connects Matter devices to Home Assistant. It is the matter.js server, the
successor of python-matter-server.

## Thread devices

Thread devices have their own network behind a border router. The router tells
everyone on the IoT VLAN how to reach it, but the pod's kernel ignores that kind
of message (`accept_ra_rt_info_max_plen` is 0). Without a route, adding a Thread
device hangs without an error, and devices that were added drop out of Home
Assistant. Matter devices on Wi-Fi are not affected.

The `thread-routes` sidecar listens for those messages and adds the routes. If
Thread devices drop out, its log shows which router it last used.

- **Why not the kernel setting:** it cannot be set from inside the pod, and the
  node's own value does not carry over. It would need `allowedUnsafeSysctls` on
  every node.
- **Why not a fixed route:** that broke when the border router was replaced.
- **Its image** is the old python-matter-server, used only for Python and `ip`.
  The matter.js image has neither.

## Going back to the Python server

The data is the old server's, and matter.js keeps the old files up to date when a
device is added or removed. So the Python server can start on the same volume.
Stop matter.js normally first: it writes those files up to 30 seconds late, and a
killed pod loses the last change.
