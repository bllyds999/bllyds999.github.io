import sys
import os
import time
import shlex
import subprocess

REMOTE_DIR = "/sdcard/Pictures/GalleryAlbums/macOS"
DEST_DIR = os.path.expanduser("~/Downloads")
DEVICE_IP = "192.168.2.100"
DEFAULT_PORT = "5555"
IMAGE_EXTENSIONS = (
  ".jpg",
  ".jpeg",
  ".png",
  ".gif",
  ".webp",
  ".bmp",
  ".heic",
  ".heif",
  ".tif",
  ".tiff",
  ".dng",
  ".raw",
)


def runAdb(args):
  try:
    return subprocess.run(["adb"] + args, capture_output=True, text=True)
  except FileNotFoundError:
    print("Error: adb not found, please install Android Platform Tools first")
    sys.exit(1)


def parseAddress(raw):
  address = raw.strip()
  if ":" not in address:
    address = address + ":" + DEFAULT_PORT
  return address


def findDeviceAddress(ip):
  for attempt in range(5):
    result = runAdb(["mdns", "services"])
    for line in result.stdout.splitlines():
      parts = line.split()
      if len(parts) < 3 or parts[1] != "_adb-tls-connect._tcp":
        continue
      address = parts[2]
      if address.startswith(ip + ":"):
        print("Detected wireless debugging port: " + address)
        return address
    time.sleep(1)
  return None


def connectDevice(address):
  result = runAdb(["connect", address])
  output = result.stdout.strip()
  if "connected to" not in output and "already connected" not in output:
    print("Error: failed to connect to " + address)
    if output:
      print(output)
    sys.exit(1)
  print("Connected to: " + address)


def listRemoteImages(serial):
  result = runAdb(["-s", serial, "shell", "ls -1p " + shlex.quote(REMOTE_DIR + "/")])
  if result.returncode != 0:
    print("Error: cannot list " + REMOTE_DIR)
    print(result.stderr.strip())
    sys.exit(1)
  names = []
  for line in result.stdout.splitlines():
    name = line.strip()
    if not name or name.endswith("/"):
      continue
    if os.path.splitext(name)[1].lower() in IMAGE_EXTENSIONS:
      names.append(name)
  return names


def pickDestination(name):
  destination = os.path.join(DEST_DIR, name)
  if not os.path.exists(destination):
    return destination
  stem, extension = os.path.splitext(name)
  index = 1
  while True:
    candidate = os.path.join(DEST_DIR, "{}_{}{}".format(stem, index, extension))
    if not os.path.exists(candidate):
      return candidate
    index = index + 1


def pullImage(serial, name):
  destination = pickDestination(name)
  result = runAdb(["-s", serial, "pull", REMOTE_DIR + "/" + name, destination])
  if result.returncode != 0:
    print(result.stderr.strip())
    return None
  if not os.path.exists(destination) or os.path.getsize(destination) == 0:
    print("Error: downloaded file is missing or empty")
    return None
  return destination


def removeRemote(serial, name):
  result = runAdb(["-s", serial, "shell", "rm -f " + shlex.quote(REMOTE_DIR + "/" + name)])
  return result.returncode == 0


def main():
  if len(sys.argv) > 1:
    address = parseAddress(sys.argv[1])
  else:
    address = findDeviceAddress(DEVICE_IP)
    if address is None:
      print("Warning: no mDNS service found for " + DEVICE_IP + ", trying default port")
      address = parseAddress(DEVICE_IP)
  connectDevice(address)

  images = listRemoteImages(address)
  if not images:
    print("No images found in " + REMOTE_DIR)
    sys.exit(0)

  print("Found {} images in {}".format(len(images), REMOTE_DIR))
  if not os.path.exists(DEST_DIR):
    os.makedirs(DEST_DIR)

  downloaded = 0
  failed = 0
  for name in images:
    destination = pullImage(address, name)
    if destination is None:
      print("Failed to download: " + name)
      failed = failed + 1
      continue
    if not removeRemote(address, name):
      print("Downloaded but failed to remove from device: " + name)
      failed = failed + 1
      continue
    downloaded = downloaded + 1
    print("Downloaded: {} -> {}".format(name, destination))

  print("Downloaded {} images, {} failed".format(downloaded, failed))
  if failed > 0:
    sys.exit(1)

  print("Removed all images from " + REMOTE_DIR)


if __name__ == "__main__":
  main()
