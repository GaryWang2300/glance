"""Makes a WAV file of a computer voice, using what each system has: say, SAPI or espeak-ng."""
import subprocess
import sys


def say(words: str, path: str) -> str:
    if sys.platform == "win32":
        script = ("Add-Type -AssemblyName System.Speech; $s = New-Object System.Speech.Synthesis.SpeechSynthesizer; "
                  f"$s.SetOutputToWaveFile('{path}'); $s.Speak('{words}'); $s.Dispose()")
        subprocess.run(["powershell", "-NoProfile", "-Command", script], check=True)
    elif sys.platform == "darwin":
        subprocess.run(["say", "-o", path, "--data-format=LEI16@16000", words], check=True)
    else:
        subprocess.run(["espeak-ng", "-v", "en-us", "-s", "140", "-w", path, words], check=True)
    return path
