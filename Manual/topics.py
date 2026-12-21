# Article ID, title, overview description, search aliases
groups = {
    'Start here': [
        ('studio','Find your way around Studio','Use the five stages and switch between Guided and Free','new version upgrade 9 intelligent guidance production plan suggestions skip help workspace'),
        ('first-trim','Make a five-second clip','Keep a highlight from one recording in Quick Edit','first trim beginner shorten one clip'),
        ('first-movie','Make your first movie','Join two shots in Studio and find the finished MP4','beginner tutorial first movie step by step'),
        ('social','Make a vertical video','Frame a phone video, mix music and add captions','phone portrait reels shorts 9:16 social video'),
    ],
    'Watch and organize': [
        ('player','Play a video','Watch files, choose subtitles or capture a still','home open playback screenshot png language rotate zoom'),
        ('library','Find and organize files','Index folders, filter files and manage history','search archive library favorites trash move'),
        ('review','Review your footage','Rate takes, save scenes and review removals','visual review keep cleanup samples storyboard'),
        ('duplicates','Compare duplicates','Find copies and choose which ones to keep','similar scan duplicate delete cleanup'),
        ('health','Check and repair video','Identify damage and save a repaired copy','broken format corruption codec health recover'),
        ('panorama','Explore 360° video','Reframe a recording and export a flat movie','insta360 insv panorama camera bookmark'),
    ],
    'Start editing': [
        ('displays','Use multiple displays','Move the picture, timeline or mixer to another screen','external monitor second display dual triple clean video output HDMI dock'),
        ('quick','Trim one video','Use Quick Edit to cut and save a selection','quick edit trim single video highlights crop'),
        ('media','Start a project','Import footage or customize a preset','new create setup import files videos combine join'),
        ('layout','Set up Studio','Arrange panels, tabs and project templates','guide layout panels templates tabs focus'),
        ('sources','Choose your shots','Organize media, mark ranges and insert clips','import library bin source collection dual viewer'),
        ('scenes','Detect scenes','Find cuts and silence in long recordings','analyze analysis automatic scene detection'),
        ('proxies','Improve preview playback','Prepare Studio copies and manage proxies','slow performance proxy cache compatible'),
    ],
    'Build a sequence': [
        ('storyboard','Arrange a storyboard','Preview shot order or make a slideshow','rough cut cards board ordered selection'),
        ('quotes','Edit from text','Build an interview from timed quotes','transcript quotes selects text speech pause srt'),
        ('compare','Compare versions','Match a scene and attach review notes','earlier cut notes match version snapshot'),
        ('edit','Cut and trim clips','Remove a pause or refine a cut','delete split shorten remove section video part middle'),
        ('cut','Refine an edit','Roll a cut or let audio lead the picture','ripple cut precision slip slide trim'),
        ('tracks','Arrange tracks','Layer shots, link clips and protect timing','lock sync overlay multitrack'),
        ('sequences','Manage sequences','Duplicate a cut or change its dimensions','fps resolution size aspect vertical portrait'),
        ('assembly','Combine camera angles','Nest sequences and switch multicam angles','compound group multicamera sync'),
        ('speed','Change clip speed','Create a speed ramp or reverse a clip','slow motion fast curve stretch duration'),
    ],
    'Picture and text': [
        ('inspector','Frame and layer shots','Crop, resize or freeze the picture','scale rotate flip transform composition inspector'),
        ('transitions','Animate a cut','Add transitions, keyframes and photo motion','crossfade dissolve pan zoom ken burns'),
        ('effects','Apply effects','Stabilize a shot, replace a background or mask a face','blur chroma key green screen'),
        ('color','Correct color','Balance shots, read scopes and apply LUTs','grading curves exposure comparison'),
        ('titles','Add titles and captions','Style text and transcribe speech','subtitles srt vtt transcript automatic captions credits'),
    ],
    'Audio Studio': [
        ('channels','Set up audio channels','Separate two microphones or route surround sound','dual mono mapping channels microphones 5.1 7.1 multichannel'),
        ('enhance','Enhance speech and automate levels','Clean up noise, adjust EQ or record a fader move','audio unit plug-in automation touch latch write voice noise'),
        ('routing','Mix groups and export WAV stems','Route tracks, share effects and deliver separate files','bus buses direct sends return reverb wav stems'),
        ('recording','Add music or narration','Record a voice-over and sync external audio','voiceover soundtrack mic replace'),
        ('audio','Mix audio','Balance speech and music or add a fade','volume audio sound quiet loud voice ducking'),
    ],
    'Projects and handoff': [
        ('projects','Save and recover projects','Restore a version or find missing files','backup offline lost relink restore reopen'),
        ('portable','Move a project','Collect media for another Mac or drive','backup portable copy transfer'),
        ('exchange','Exchange timeline cuts','Import and export OTIO or FCPXML, or export AAF or EDL','AAF OTIO FCPXML interchange exchange cmx export cuts other editor'),
    ],
    'Check and export': [
        ('check','Check before exporting','Inspect gaps, warnings, blockers and disk space','quality control qc technical preflight validation findings'),
        ('delivery-set','Export several versions','Make landscape, portrait, WAV and SRT files together','delivery set batch compare 16:9 9:16 formats'),
        ('finished','Find and verify exports','Check the revision and locate the finished movie','finished receipt checksum earlier missing history verify'),
        ('deliver','Export a movie','Save an MP4 or export a selected range','share render deliver save video file convert'),
        ('queue','Manage exports','Monitor, pause or retry a batch','queue restart failure jobs'),
    ],
    'Help and reference': [
        ('troubleshooting','Fix a problem','Find a solution by symptom','troubleshoot help errors failed broken problems'),
        ('glossary','Glossary','Look up editing terms in plain English','definitions jargon terminology meaning'),
        ('formats','Compare formats','Check compatibility and choose export settings','codecs container formats specs compatibility prores hevc'),

        ('settings','VideoNest Settings','Choose playback, archive and review defaults','preferences configure language protection'),
        ('shortcuts','Keyboard shortcuts','Look up Studio keys by action','hotkeys controls commands'),
    ]
}

# Attach each screenshot after the indicated task, counted from one.
shots = {
'player': [(1,'Watch','Open Video and Open Folder are available on the picture. The bottom row also has project shortcuts.'),(2,'AG09-Window','Player transport controls appear below the picture.')],
'library': [(2,'AG11-Archive','Archive Library keeps the list of indexed folders.'),(3,'AG10-Filter','The sidebar shows the active filter and matching videos.')],
'review': [(1,'Home-review','Open a folder in Review to start rating videos.'),(3,'AG10-Review','Compare ratings and thumbnails in Visual Review.'),(6,'86-kept','Only one of the two keepers is visible. Check the counts before choosing which clips to use.'),(7,'AG11-Cleanup','Check the proposed moves in Review Cleanup.')],
'duplicates': [(1,'AG11-Scan','Confirm the scan scope before starting.'),(2,'86-duplicates','Mark sets a file aside. Move to Trash acts on the file immediately. Keep protects the lower copy.')],
'health': [(2,'AG11-Health','Select the scope of the health check.'),(3,'AG11-Repair','Compare the original duration with the recoverable frame count.')],
'panorama': [(1,'camera','The four viewing modes and bookmark controls shown together in an isolated camera panel.'),(2,'AG09-Panorama','In Panorama, the on-screen prompt indicates that you can click to inspect a direction.')],
'quick': [(1,'86-Quick-Precision','The highlighted portion of the filmstrip is the current selection.'),(2,'86-Quick-Focus','Compare the paddle position in the first and last frames. Use Tab to switch between them.')],
'media': [(2,'v9-setup','Automatic takes the timeline format from the first supported video.'),(2,'v9-advanced','Expand Advanced Settings to check tracks, proxy generation and backups.'),(5,'v9-browser','Browse preset categories or search by name.'),(6,'v9-custom','Custom settings include picture size, frame rate and track counts.')],
'layout': [(1,'86-edit','Guided shows an action below the stage row. Free hides that advice.'),(3,'v9-compact','A compact layout gives more room to the picture and timeline.')],
'sources': [(1,'v9-media','The Media Library shows project sources and their details.'),(5,'Shelf-Dark','Use the numbered thumbnails to check scene order.')],
'scenes': [(1,'scenes','Choose the source before running the analysis.')],
'proxies': [(2,'86-proxies','The source list shows whether each clip uses its original or a proxy.')],
'edit': [(1,'86-edit','Find Split above the timeline and align the playhead with the cut.')],
'cut': [(1,'v9-cut','Cut shows the current shot next to the following shot.')],
'tracks': [(1,'tracks','Select a track on the left to change its controls on the right.')],
'sequences': [(3,'v9-settings','Choose Landscape, Portrait or Square and verify the dimensions.')],
'assembly': [(1,'assembly','Use the three tabs to group clips, create a multicam sequence or switch angles.')],
'speed': [(1,'speed','A horizontal line shows a constant rate. The Ramp menu changes its shape.')],
'inspector': [(1,'inspector','Check the scope above Transform before changing multiple clips.')],
'transitions': [(1,'motion','The Cut menu selects the transition. The duration field is below it.')],
'effects': [(1,'v9-effects','Compare effect thumbnails on the same frame.')],
'color': [(1,'v9-color','Use the scope tabs to the right of the sequence viewer.')],
'titles': [(1,'v9-titles','Use Add at Playhead for a title or Auto Captions for a transcript draft.')],
'recording': [(1,'voice','Check the input status above the preview before recording.'),(2,'86-sync','External Sync uses a reference clip and a separate recording.'),(4,'music','Choose when to start the music and whether to lower it under speech.')],
'audio': [(1,'v9-audio','Compare individual track levels and the master meter.'),(3,'duck','Choose separate voice and music tracks before previewing the reduction.')],
'projects': [(1,'80-projects','Select a saved project to inspect its versions and original media.')],
'portable': [(1,'86-portable','Paddle.mp4 is optional and already checked. Clear it to leave that entire recording out of the handoff.')],
'deliver': [(1,'v9-output','Choose a format in Deliver before opening Review Export.'),(2,'v9-review','Review the range, output settings and destination before adding a job.')],
'queue': [(1,'v9-queue','Completed jobs have a folder button. Open Finished for verification.')],
'exchange': [(1,'86-edit','Use Project at the top left to export timeline cuts.')],
'settings': [],
'shortcuts': [(2,'86-edit','In, Out, Mark and Split appear above the Studio timeline.')],
}

# These pairs follow the task, independent of sidebar order.
related = {
    'studio': ('first-movie','layout'), 'displays': ('layout','review'),
    'storyboard': ('sources','scenes'), 'quotes': ('titles','compare'), 'compare': ('projects','check'),
    'channels': ('audio','routing'), 'enhance': ('audio','recording'), 'routing': ('channels','delivery-set'),
    'check': ('deliver','finished'), 'delivery-set': ('routing','finished'), 'finished': ('queue','check'),
    'first-trim': ('first-movie','quick'), 'first-movie': ('edit','social'),
    'social': ('titles','audio'), 'player': ('first-trim','review'),
    'library': ('review','duplicates'), 'review': ('scenes','media'),
    'duplicates': ('health','library'), 'health': ('formats','proxies'),
    'panorama': ('player','quick'), 'quick': ('first-trim','media'),
    'media': ('edit','layout'), 'layout': ('sources','first-movie'),
    'sources': ('scenes','edit'), 'scenes': ('sources','cut'),
    'proxies': ('projects','formats'), 'edit': ('deliver','cut'),
    'cut': ('tracks','transitions'), 'tracks': ('assembly','audio'),
    'sequences': ('social','assembly'), 'assembly': ('cut','recording'),
    'speed': ('transitions','audio'), 'inspector': ('transitions','effects'),
    'transitions': ('effects','titles'), 'effects': ('color','inspector'),
    'color': ('effects','deliver'), 'titles': ('social','deliver'),
    'recording': ('audio','tracks'), 'audio': ('deliver','recording'),
    'projects': ('portable','proxies'), 'portable': ('projects','exchange'),
    'deliver': ('queue','formats'), 'queue': ('troubleshooting','deliver'),
    'exchange': ('portable','formats'), 'troubleshooting': ('settings','glossary'),
    'glossary': ('first-movie','shortcuts'), 'formats': ('deliver','exchange'),
    'settings': ('shortcuts','troubleshooting'), 'shortcuts': ('edit','layout')
}
beginner = set('studio check finished first-trim first-movie player library review quick media layout edit projects deliver queue troubleshooting glossary settings shortcuts'.split())
advanced = set('routing enhance assembly speed effects color exchange formats'.split())

shots.update({
    'studio': [(1,'86-edit','The five stages stay visible. Use the tool menu beside 05 Export to choose Precision Edit.'),(2,'86-free','Free hides the advice row and keeps the playhead at the same cut.')],
    'displays': [(1,'v9-compact','The Displays icon sits just to the left of Layout in Studio.')],
    'storyboard': [(1,'v9-media','Select files in order before opening Storyboard.'),(2,'v9-board','Use the arrows to change the order. Click Preview Order to start the viewer.')],
    'quotes': [(1,'v9-quotes','Play a timestamp and add the segments you want. The viewer starts when you audition a passage.')],
    'compare': [(1,'v9-compare','The same frame in two sequences. The portrait copy still needs reframing.')],
    'channels': [(2,'v9-channel','Check the source count and master format before changing Mapping.')],
    'enhance': [(2,'v9-chain','The EQ band controls sit between dialogue cleanup and the effect chain.'),(4,'v9-ride','Choose a curve and a mode before starting playback.')],
    'routing': [(1,'v9-groups','Both tracks still go straight to Master. Assign a track before listening to the Dialogue group.'),(3,'v9-set','The WAV section lists the available master, buses and tracks.')],
    'check': [(2,'v9-check','No open findings, but the destination is still pending. Choose a file to include the space check.')],
    'delivery-set': [(1,'v9-set','Compare the edges before keeping both movies. Select the output folder with Destination.')],
    'finished': [(1,'v9-receipt','Full movie, audio and subtitles each have a separate receipt.')],
    'first-trim': [
        (1,'home-quickEdit','Open Quick Edit from Home.'),
        (2,'quick-times','The two time fields select exactly five seconds.'),
        (3,'86-demo-quick','The gold handles mark the five seconds to keep. The dimmed frames fall outside the selection.'),
        (4,'quick-export','Optional settings under Export Options control the format of the saved copy.')],
    'first-movie': [
        (1,'home-studio','Start a new project from the Studio section of Home.'),
        (2,'v9-setup','Your own project name, folder and preview will appear here.'),
        (3,'86-edit','The playhead is just before the cut from Wide.mp4 to Detail.mp4. Watch the park view change to a close-up of the kingfisher.'),
        (3,'park-cut','The last frame of Wide.mp4 and the first frame of Detail.mp4. At 25 fps these frames are just 0.04 seconds apart.'),
        (4,'v9-check','Check the whole sequence. Destination pending means disk space still needs checking.'),
        (5,'v9-output','Select the sharing format before you review the movie.'),
        (5,'v9-review','The two shots now make one ten-second movie. Your output dimensions may differ.'),
        (6,'v9-queue','Find the completed MP4. This batch also includes separate sound and subtitle files.')],
    'social': [
        (1,'v9-portrait','Shorts & Reels uses a 1080 × 1920 frame. The wide source is letterboxed before reframing.'),
        (2,'inspector','Use the Image menu to change Fit to Fill.'),
        (3,'duck','Give the voice and music tracks separate roles.'),
        (4,'v9-titles','Use Auto Captions or import timed text before choosing Burn into Movie.'),
        (5,'v9-set','Check the tall frame in the right preview and inspect the crop.')],
    'troubleshooting': [
        (1,'home-cleanUp','Use Video Health under Clean Up to check the original file.'),
        (1,'delivery','If Review Export shows Cannot Decode, check the source file before trying to export again.'),
        (2,'86-proxies','Use Relink Offline Media by Folder to reconnect moved originals.'),
        (4,'tracks','Look for a locked track before moving clips.'),
        (8,'v9-queue','Use the folder control beside a completed file to find it in Finder.'),
        (10,'80-projects','Choose the saved project to check available versions.')],
    'formats': [(2,'80-deliver-panel','This example selects ProRes 422 for a master.'),(3,'v9-review','Compare the output summary with your delivery requirements.')],
    'glossary': [(3,'86-edit','The vertical playhead crosses the ruler, picture track and sound track.')],
})
shots['quick'] += [(4,'demo-crop','Choose an aspect ratio before moving the crop handles.'),
                   (5,'quick-ranges','Check the range order before saving a joined movie.'),
                   (7,'quick-export','Review the container, resolution and quality before applying settings.')]
shots['media'] += [(5,'v9-podcast','Search by production type, such as Video Podcast.'),
                   (6,'v9-invalid','The warning explains why Create Project is disabled for this frame size.'),
                   (5,'v9-multicam','Star a preset to locate it in Favorites.'),
                   (9,'v9-podcast','Video Podcast starts in Audio. Check the track count and output format on the right.')]
shots['effects'] += [(4,'park-effects','Clip controls include the chroma key and mask tools.'),
                     (5,'demo-mask','A rectangular pixelation mask with adjustable edges and position.')]
shots['color'] += [(2,'demo-curves','Compare the original and the grade on a single frame.'),(1,'park-grade','Find Cinematic Looks above the three color wheels.')]
shots['titles'] += [(2,'demo-title','The example title is centered in the picture. Change its motion in the style controls.')]
shots['deliver'][1] = (1,'v9-review','Check the range, output settings and destination before adding a job.')
shots['recording'].append((5,'v9-beats','Only nine of the requested beats fit before the sequence ends.'))
shots['audio'].append((6,'v9-master','Use Analyze Mix for the sequence and Check exported audio for the saved file.'))
shots['duplicates'].insert(0,(1,'home-cleanUp','Start a duplicate scan from Clean Up.'))
shots['edit'].append((3,'86-edit','The Match Frame command is above the ruler.'))

# Arrow tips are percentages of each unmodified screenshot. Direction points at the control.
shots['review'] += [
    (2,'86-summary','Two videos have Keep ratings. Create the project here before choosing Done.'),
    (2,'86-skipped','With no Keep ratings, the project button is absent. Open Skipped to revisit a missed video.')]
shots['settings'] = [
    (1,'86-general','Enable Resume folders paused to return to a saved folder review. User Guide opens help for this category.'),
    (8,'86-review','Adjust how VideoNest samples long videos and advances after each decision.'),
    (9,'86-search','Search for proxy to find matching settings across categories. Clear the search to return to the current category.'),
    (11,'86-keys','Check the active keyboard assignments before a review.')]
shots['shortcuts'] = [(9,'86-keys','Keyboard Shortcuts shows the keys assigned on this Mac.')]
shots['titles'].append((4,'86-recut','Check the shortened marker before committing the recut to a new sequence.'))
shots['color'].append((3,'86-hlg','Check that Color is set to Rec.2100 HLG before choosing HEVC for delivery.'))
shots['deliver'].append((7,'86-client','Use the time beside a comment to check the matching edit.'))
shots['exchange'] = [(4,'86-aaf','Two stereo tracks produce four mono WAV files. Read the report before choosing a destination.')]
shots['color'].append((7,'86-signal','Read the signal at the playhead before display mapping. This example uses a synthetic park shot in an HLG sequence.'))
pins = {
 '86-portable': [(24,38,'left','Optional source'),(15,68,'down','Destination')],
 '86-summary': [(82,38,'right','Keep count'),(48,66,'up','Create project'),(83,7,'right','Done')],
 'v9-setup': [(20,20,'down','Project name'),(19,38,'up','Automatic'),(26,92,'left','Storage choice'),(87,87,'down','Create Project')],
 '86-edit': [(15,4,'up','Project menu'),(64,71,'down','Playhead'),(66.3,84,'up','Join between shots'),(54,8,'left','Tool menu')],
 '86-free': [(96,10,'up','Free or Guided'),(54,8,'left','Tool menu')],
 'v9-compact': [(46,6,'up','Displays'),(54,6,'up','Layout')],
 'v9-media': [(82,20,'up','Add to Library'),(88,28,'up','Select Visible'),(95,28,'up','Storyboard')],
 'v9-output': [(34,11,'up','05 Export'),(68,31,'right','H.264 MP4'),(84,58,'down','Review Export')],
 'v9-review': [(70,16,'up','Entire Sequence'),(69,34,'up','Output format'),(73,91,'down','Choose Destination'),(91,91,'down','Add to Queue')],
 'v9-check': [(18,17,'up','Delivery format'),(56,17,'up','Destination'),(71,17,'up','Run Check'),(89,9,'up','Review Export')],
 'v9-queue': [(83,9,'up','Finished receipts'),(92,68,'up','Show the movie in Finder')],
 'v9-receipt': [(83,29,'up','Verify file'),(92,29,'up','Show in Finder')],
 'v9-effects': [(44,11,'up','Effects tool'),(67,49,'right','Effect previews')],
 'v9-audio': [(54.5,20.8,'down','Enhance'),(59.5,20.8,'down','Mix'),(65,20.8,'down','Master')],
 'v9-set': [(22,60,'up','Movie versions'),(82,13,'up','Destination folder'),(63,37,'up','WAV depth'),(90,91,'down','Queue files')],
 'v9-board': [(55,15,'down','Move a scene'),(79,66,'down','Preview Order'),(72,92,'down','New Sequence')],
 'v9-quotes': [(53.8,20,'down','Add a quote'),(12,82,'down','Manual quote label'),(89,92,'down','Create Sequence')],
 'v9-compare': [(75,10,'up','Choose B'),(29,58,'up','Match Scene')],


 'home-studio': [(23,59,'left','Studio'),(37,53,'down','New Project'),(44,69,'up','Effects')],
 'home-quickEdit': [(23,49,'left','Quick Edit'),(62,67,'down','Choose Video')],
 'home-cleanUp': [(23,28,'left','Clean Up'),(55,64,'down','Find Duplicates'),(70,64,'down','Video Health')],
 'quick-times': [(26,41,'down','In · 2 seconds'),(74,41,'down','Out · 7 seconds'),(67,83,'right','Set Selection')],
 '86-demo-quick': [(29,73,'down','Selected frames'),(30,87,'down','Preview Selection'),(33.8,94,'right','Trim'),(89,93,'down','Export')],
 'quick-export': [(43,11,'down','Container'),(52,41,'down','Encoding quality'),(77,92,'right','Apply')],
 'quick-ranges': [(83,46,'down','Change range order'),(83,83,'down','Save Joined')],
 'demo-crop': [(49,34,'up','Aspect ratio'),(17,68,'down','Crop corner'),(82,90,'down','Apply to Preview')],





 'demo-title': [(59,8,'up','Add at Playhead'),(74,8,'up','Auto Captions'),(33,74,'down','Text keyframes'),(89,94,'down','Apply to Sequence')],
 'v9-titles': [(59,8,'up','Add at Playhead'),(74,8,'up','Auto Captions'),(90,94,'down','Apply to Sequence')],
 'demo-curves': [(52,13,'up','Split comparison'),(36,37,'right','Comparison divider'),(76,85,'down','RGB curves')],
 'park-effects': [(40,12,'left','Add Chroma Key'),(73,17,'right','Add Mask'),(39,91,'left','Analyze and Stabilize')],
 'demo-mask': [(49,31,'down','Mask in the preview'),(33,53,'left','Add Key'),(59,88,'down','Feather')],
 'duck': [(52,34,'left','Voice track'),(45,44,'left','Music track'),(45,60,'up','Reduction')],
 'tracks': [(78,10,'up','Add a video track'),(89,10,'up','Add an audio track'),(92,21,'up','Lock')],
 '86-proxies': [(55,34,'up','Relink by folder'),(23,73,'left','Generate Proxy')],
 '80-deliver-panel': [(63,53,'down','ProRes 422'),(57,89,'down','Review Export')],
}
