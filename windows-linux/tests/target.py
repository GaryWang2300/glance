"""A window standing in for someone's app: white, with a red patch. Writes down where the patch is and which keys it gets."""
import json
import sys
import tkinter as tk
from pathlib import Path

if sys.platform == "win32":
    import ctypes

    ctypes.WinDLL("shcore").SetProcessDpiAwareness(2)
root = tk.Tk()
root.title("Glance test target")
root.geometry("520x300+60+60")
page = tk.Canvas(root, bg="white", highlightthickness=0)
page.pack(fill="both", expand=True)
patch = tk.Frame(page, bg="#ff0000", width=140, height=80)
patch.place(x=200, y=120)
keys, clicks = [], []
root.bind("<KeyPress>", lambda e: keys.append(e.keysym.lower()))
root.bind("<ButtonPress-1>", lambda e: clicks.append([e.x_root, e.y_root]))
out = Path(sys.argv[1])


def update():
    text = json.dumps({"patch": [patch.winfo_rootx(), patch.winfo_rooty(), 140, 80], "keys": keys, "clicks": clicks, "focus": bool(root.focus_displayof())})
    temp = out.with_suffix(".tmp")
    temp.write_text(text)
    try:
        temp.replace(out)
    except PermissionError:
        pass  # being read right now
    root.after(100, update)


root.lift()
root.after(300, root.focus_force)
update()
root.mainloop()
