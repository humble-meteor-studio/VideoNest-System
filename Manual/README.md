# VideoNest User Guide

Open [index.html](index.html) directly in a browser. Share that one file. It includes all topics, search, illustrations and screenshots. No server, account or installation is required.

## Update the guide

1. Edit the HTML fragment for the task. Begin with a short paragraph describing the result. Use an h2 for each smaller task, ordered lists for steps, strong for control labels and kbd for keys.
2. Register each article in the relevant group in topics.py. Its filename stem is the page link. Section links combine the page ID with the normalized heading. The 13 Settings links use the fixed names in SettingsCatalog65.swift. Check incoming links and search aliases in guide.js when changing headings.
3. Put reviewed PNGs or simple lossy WebP images in images and register each in shots with the one-based section number and a caption. Check image placement after reordering sections. Check the build label in build.py when adding captures from another version.
4. From the project root, run `python3 -B Manual/build.py` and `python3 -B Manual/build.py --check`. Keep the rebuilt index.html with the sources.
5. Open the file offline. Follow the first movie walkthrough, search for a new term, open a section link and check the screenshots in a narrow window.

## Coverage and images

Instructions follow VideoNest 10.2.0 build 86. Use StudioGuide.swift to check the stage and tool names. Check the actual SwiftUI views for individual actions, including Project, Home and the Player menus.

- The Studio capture uses build 85. The other four Home sections retain the build 83 captures. All use the 900 × 560 layout.
- Images prefixed v9 come from the build 64 PlayerCore module in disposable profiles. The park and harbor examples use synthetic footage. Selected disclosure groups were opened and previews cued in the test harness. The queue and receipts show a real export of disposable practice clips.
- Remaining build 58 and 59 images document older controls. Some have illustrative film frames composited into the original interface and are marked as simulated. The park-cut pair illustrates the change at six seconds at 25 fps.
- Use only synthetic media and inspected test captures. Keep private recordings, home folders and desktop captures out of the guide.

## Usability review

For the earlier 8.1 review, see the [beginner](review-beginner.md), [hobby filmmaker](review-hobby.md) and [experienced editor](review-expert.md) findings and the proposed hands-on exercises. These are expert walkthroughs of the documentation. They do not measure real user performance.

- The level selector filters the overview. The sidebar and search keep all guides available. Set level membership and related links in topics.py.
- Each entry in pins uses the original screenshot’s horizontal and vertical percentages, arrow direction and a short label. Numbers follow list order. Open the screenshot to check marker positions at both sizes. Hide markers to inspect the controls.
- The two shots are six and four seconds long. The Quick Edit example selects the interval from two to seven seconds.
- Run `node --check Manual/guide.js` before packaging.

## Help menu in VideoNest 10.2

Choose **Help → VideoNest User Guide** for the overview or **Help → Help for This Workspace** for the active view. The build script packages the guide and local entry pages in Contents/Resources/UserGuide before signing. Keep the entry list in build.sh and Tests/Audit.sh aligned with the workspace and sheet routes in the Swift source. Changing the guide requires a new signed build. Do not edit an installed app bundle.

## Repeat the offline browser check

With Chrome and Node's playwright-core available, run `node Manual/test-guide.cjs`. Supply the path of a built .app as a final argument to check that its guide matches the standalone file and that every Help entry opens the intended article. The test uses an offline browser context. It checks navigation, search results, levels, inline image decoding, marker visibility and original-size viewing. It does not drive the native application.
