---
name: post-picture
description: Plan and generate the pictures of a post in the house style with the Higgsfield CLI. Use when writing a post that needs an illustration (leave a placeholder), and when the author asks to generate, make or redo a picture, an illustration, a figure or the art of a cover for a post or a page.
---

# The pictures of a post, with Higgsfield

Two moments. While a post is written, a picture is only a placeholder. A picture is generated when the author
asks for it, and never before: it costs credits and it sends the prompt to a service outside this machine.

`brand/README.md` has the house style. This file is the routine around it.

## 1. While writing: a placeholder

Where an illustration helps, put a visible blockquote in `index.md`, as for a screenshot that is still needed:

```markdown
> [PICTURE NEEDED: break-the-glass.jpg. Figure 5: Break the glass. Shows: a notebook inside a sealed glass
> case, with a small emergency hammer next to it. One corner of the glass is broken. Labels: none. Magenta:
> the crack.]
```

- **The name** is the file it becomes in `images`, in lower case letters with hyphens.
- **Shows** is the subject, as `-Prompt` takes it: things and where they stand, no style and no colours. Things
  a reader knows at a glance: a notebook, a parcel, a padlock, a gear, a folder, a barrier. Name a thing so that
  it cannot be read as another one: "a paper notebook with a spiral", because "a notebook" is also a laptop.
- **Labels** are the words and numbers the picture may show. Few and short: a generator cannot spell much.
- **Magenta** is the one thing that is wrong, broken or does not fit. Leave it out when nothing is.
- Do not add the line `![...][NN]` or its definition `[NN]: images/<name>` yet. A definition that points to a
  file that is not there is an error of the linter `links` and stops a preview. The placeholder is a warning.
- A diagram with boxes and arrows is drawn in draw.io, not generated. A screenshot is taken.

## 2. When asked: say what will be sent, then generate

1. **The prompt comes from the script**, not from your own words. Only the subject, the labels and what the
   magenta is for are yours to fill in, from the placeholder:

   ```powershell
   ./cover.ps1 -Prompt '<Shows>' -Wide                                  # a picture inside a post, 16:9
   ./cover.ps1 -Prompt '<Shows>' -Wide -Label overwrite, immutable -Magenta 'the piece that does not fit'
   ./cover.ps1 -Prompt '<Shows>'                                        # the art of a cover, square, no text
   ```

   A wide prompt asks for `idontlikeai.dev` in the bottom right corner. A square one asks for no text at all:
   `./cover.ps1` sets the title and the name of the site on a cover itself.

2. **Pick the model** for this picture, see [Which model](#which-model), **and ask what it costs.** This
   creates nothing:

   ```powershell
   higgsfield generate cost gpt_image_2_6 --prompt $prompt --aspect_ratio 16:9 --resolution 2k --quality high
   ```

3. **Tell the author, and wait for a yes.** One table for each picture, then the prompt in full:

   | What         | Inside a post   | The art of a cover |
   | ------------ | --------------- | ------------------ |
   | Model        | `gpt_image_2_6` | `gpt_image_2_6`    |
   | Aspect ratio | `16:9`          | `1:1`              |
   | Resolution   | `2k`            | `2k`               |
   | Quality      | `high`          | `high`             |
   | Format       | `png`           | `png`              |
   | Count        | 1               | 1                  |
   | Credits      | from step 2     | from step 2        |

   The table shows the usual choice. Fill in the model you picked, say in one sentence why it fits this
   picture, and name one other model with its credits, so that the author can choose. Say which file it becomes
   and in which post. A yes is for the pictures that were shown, not for the next ones.

4. **Generate.** Pass the prompt as a variable, so that its quotes arrive as they are:

   ```powershell
   $prompt = ./cover.ps1 -Prompt '<Shows>' -Wide 6>$null
   higgsfield generate create gpt_image_2_6 --prompt $prompt --aspect_ratio 16:9 --resolution 2k `
       --quality high --output_format png --wait --json
   ```

   The answer has the address of the result. Save it outside the repository:

   ```powershell
   $file = Join-Path ([System.IO.Path]::GetTempPath()) '<name>.png'
   Invoke-WebRequest -Uri '<address of the result>' -OutFile $file
   ```

5. **Look at it** with the Read tool before it goes into the post. Generate again, after saying so, only for
   what is plainly wrong:

   - `idontlikeai.dev` is there once, spelled right, small, bottom right, grey and without glow.
   - Every label is spelled right, and there is no other text.
   - The background is flat and near-black, and the colours are cyan, blue, a little magenta and white.
   - It is wide, and nothing is cut off at an edge.

   A matter of taste is the author's: show the picture and ask.

6. **Put it in the post.**

   ```powershell
   ./cover.ps1 -Picture $file -Post posts/<folder> -Name <name>.jpg   # inside a post
   ./cover.ps1 posts/<folder> -Image $file                            # the cover, with the title on it
   ```

   For a picture inside a post, replace the placeholder with `![Figure N: <caption>][NN]` and add
   `[NN]: images/<name>.jpg` to the link reference definitions, with the next free number. The caption is the
   author's, like `feature_image_alt`: propose it, and say that you did.

7. **Check** with `./preview.ps1`, and say which pictures were made, with which model and for how many credits.

## Which model

The picture decides. Count its labels first: text is where the generators differ most.

| The picture                                   | Model            | Settings                        | Credits |
| --------------------------------------------- | ---------------- | ------------------------------- | ------- |
| No labels, or one or two: the usual one       | `gpt_image_2_6`  | `2k`, quality `high`            | 2       |
| Several labels, numbers, two rows to compare  | `ideogram_4_6`   | `2k`, quality `high`, see below | 3.25    |
| A try, to see whether the subject works       | `nano_banana_3`  | `1k`                            | 0.5     |
| The art of a cover: square, no text           | `nano_banana_3`  | `2k`, `1:1`                     | 0.75    |
| A picture that came out well but small        | the same again   | a higher `resolution`           | ask     |

- **`gpt_image_2_6`** follows a long prompt with rules closely: the flat background, the few colours, what
  never to draw. Quality `medium` at `1k` is 1 credit, `xhigh` at `2k` is 3.5.
- **`ideogram_4_6`** is made for text in a picture. Always pass `--magic_prompt off`: with it on, the service
  rewrites the prompt, and the house style is in the prompt.
- **`nano_banana_3`** is the cheapest that takes 16:9. Use it to try a subject before the picture that counts,
  and for a cover, where the title hides small flaws and there is no text to spell.
- **Not for this style:** `flux_3_1_image` (photographs and texture are what it is good at), the models with
  `soul`, `kling`, `relight`, `skin` or `stylist` in their name (people), and `image_auto`, which picks a model
  itself: the author wants to know which one.
- The credits are what `higgsfield generate cost` answered on 2026-12-28. Ask again every time: step 2.
- `higgsfield model list --image` lists what there is now, and `higgsfield model get <model>` the settings a
  model takes. A new model is worth a try with a subject that worked before.

This table started from what the models are known for, not from pictures made here. When the author says a
picture is good or bad, add a row below: that is worth more than the table.

| Date       | Picture         | Model and settings          | What came of it                                     |
| ---------- | --------------- | --------------------------- | --------------------------------------------------- |
| 2026-12-28 | break-the-glass | `gpt_image_2_6`, 2k, high   | The agent's own look, the author has not judged it: |
|            |                 |                             | flat line art as asked, the address right           |
| 2026-12-28 | break-the-glass | `nano_banana_3`, 2k         | The agent's own look: the address right, but drawn  |
|            |                 |                             | as a 3D box with shading, a laptop for "notebook",  |
|            |                 |                             | and the path runs off the left edge                 |

## Rules

- No commit, as everywhere in this repository. The pictures are committed with the post when the author asks.
- When `higgsfield` says it is not signed in, ask the author to run `higgsfield auth login`. Do not print the
  account or a token.
- Nothing of a post that is not public yet goes into a prompt beyond the subject of the picture.
- When the style changes, it changes in the theme and in `tools/cover.py`, not in a prompt written here.
