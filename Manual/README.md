# VideoNest User Guide

Open [index.html](index.html) directly in a browser. Share that one file. It includes all topics, search, illustrations and screenshots. No server, account or installation is required.

## Update the guide

1. Edit the HTML fragment for the task. Begin with a short paragraph describing the result. Use an h2 for each smaller task, ordered lists for steps, strong for control labels and kbd for keys.
2. Register each article in the relevant group in topics.py. Its filename stem is the page link. Section links combine the page ID with the normalized heading. Check incoming links and search aliases in guide.js when changing headings.
3. Put reviewed PNGs in images and register each in shots with the one-based section number and a caption. Check image placement after reordering sections. Check the build label in build.py when adding captures from another version.
4. From the project root, run `python3 -B Manual/build.py` and `python3 -B Manual/build.py --check`. Keep the rebuilt index.html with the sources.
5. Open the file offline. Follow the first movie walkthrough, search for a new term, open a section link and check the screenshots in a narrow window.

## Coverage and images

Instructions follow VideoNest System 8.1.0 build 60. The starting points are the app menus, Home tasks, Studio project and sequence menus, workspace strip and Settings. Check new commands against these areas before publishing. The guide has been checked in a browser. Full end-to-end testing in the installed app is still pending.

- Build 59 Studio workspaces and Guided Edit come from local test captures. SetupLayout, Review80 and Projects80 images come from the build 59 regression run. Watch.png is the Home-watch capture.
- Additional build 59 panels were rendered from the testable PlayerCore module in an isolated profile using synthetic footage. The camera controls are shown in a separate test panel. Some controls are disabled when a camera, source or input is absent.
- Build 58 captures with AG, Quick or Shelf prefixes come from the candidate player and home tests. The icon is the local VideoNest artwork.
- Use only synthetic media and inspected test captures. Never include a personal folder, a private recording or a desktop capture.
