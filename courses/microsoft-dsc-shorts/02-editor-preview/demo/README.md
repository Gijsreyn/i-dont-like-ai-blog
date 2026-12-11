# Recording the editor preview

The files of a 45–55 second vertical sneak preview, not a full lesson. The
[script](../script.md) has the narration, the cues, and how the footage was recorded.

## The files

- [preview.dsc.yaml](preview.dsc.yaml) starts with the deliberate typo
  `Microsoft.Windows/EnviromentVariable` and only the property `name`.
- [preview.dsc.json](preview.dsc.json) is the valid equivalent: `name`, `scope`, and
  `value` of the user variable `DSC_PREVIEW`.

## Real editor footage

The Short is one take of VS Code Insiders with the DSC completion extension, cut to the
narration. It was recorded in this order, and a new take keeps it:

1. Open the YAML. Hover the typo, press Ctrl+., and choose
   **Change to 'Microsoft.Windows/EnvironmentVariable'**.
2. On a new line under `name`, press Ctrl+Space: `scope`, `value`, and `_exist`. Choose
   `value` and type `Hello from DSC`. Type `sc`, accept `scope`, press Ctrl+Space, and
   pick `currentUser`. Hover `scope`. Save.
3. Open the JSON, which starts without `value`. On a new line after `name`, press
   Ctrl+Space, accept `value`, type `Hello from DSC`, and a comma.
4. Return to the YAML and click the **What-if** CodeLens, never Apply. Hold the diff
   and the notification.

Show only the demo editor: no chat, other projects, credentials, or team messages. Write
down the versions of Insiders, the extension, and DSC in the script.

## Read-only command check

[capture.ps1](capture.ps1) saves the installed DSC version and the What-if output of the
valid JSON document to `output/`. It does not record the editor. It restricts resource
discovery to the folder of the selected DSC executable while it runs, as the other
captures of the courses do, and restores the previous value.

```powershell
.\capture.ps1
# If dsc is not in PATH:
.\capture.ps1 -DscPath 'C:\path\to\dsc.exe'
```

## Narration

JSON is said "jay-son", like Jason. YAML is said "yam-ul", in two syllables. The
[course pronunciation file](../../pronunciation.json) maps those words for ElevenLabs
without changing the narration or the cues. The build with the cloned voice sends 669
characters: ask the author first.