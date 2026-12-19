# Article ID, title, overview description, search aliases
groups = {
    'Walkthroughs': [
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
        ('quick','Trim one video','Use Quick Edit to cut and save a selection','quick edit trim single video highlights crop'),
        ('media','Start a project','Import footage or customize a preset','new create setup import files videos combine join'),
        ('layout','Set up Studio','Follow Guided Edit and arrange the workspace','guide layout panels templates tabs focus'),
        ('sources','Choose your shots','Organize media, mark ranges and insert clips','import library bin source collection dual viewer'),
        ('scenes','Detect scenes','Find cuts and silence in long recordings','analyze analysis automatic scene detection'),
        ('proxies','Improve preview playback','Prepare Studio copies and manage proxies','slow performance proxy cache compatible'),
    ],
    'Build a sequence': [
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
    'Sound': [
        ('recording','Add music or narration','Record a voice-over and sync external audio','voiceover soundtrack mic replace'),
        ('audio','Mix audio','Balance speech and music or add a fade','volume audio sound quiet loud voice ducking'),
    ],
    'Save and share': [
        ('projects','Save and recover projects','Restore a version or find missing files','backup offline lost relink restore reopen'),
        ('portable','Move a project','Collect media for another Mac or drive','backup portable copy transfer'),
        ('deliver','Export a movie','Save an MP4 or export a selected range','share render deliver save video file convert'),
        ('queue','Manage exports','Monitor, pause or retry a batch','queue restart failure jobs'),
        ('exchange','Send cuts to an editor','Export an OTIO timeline or an EDL','interchange exchange cmx export other editor'),
    ],
    'Help and reference': [
        ('troubleshooting','Fix a problem','Find a solution by symptom','troubleshoot help errors failed broken problems'),
        ('glossary','Glossary','Look up editing terms in plain English','definitions jargon terminology meaning'),
        ('formats','Compare formats','Check compatibility and choose export settings','codecs container formats specs compatibility prores hevc'),

        ('settings','Change settings','Choose playback, archive and review defaults','preferences configure language protection'),
        ('shortcuts','Keyboard shortcuts','Look up Studio keys by action','hotkeys controls commands'),
    ]
}

# Attach each screenshot after the indicated task, counted from one.
shots = {
'player': [(1,'Watch','Use the bottom row to open files or a folder.'),(2,'AG09-Window','Player transport controls appear below the picture.')],
'library': [(2,'AG11-Archive','Archive Library keeps the list of indexed folders.'),(3,'AG10-Filter','The sidebar shows the active filter and matching videos.')],
'review': [(1,'Home-review','Open a folder in Review to start rating videos.'),(3,'AG10-Review','Compare ratings and thumbnails in Visual Review.'),(6,'review','Check the Kept Videos selection before creating your project.'),(7,'AG11-Cleanup','Check the proposed moves in Review Cleanup.')],
'duplicates': [(1,'AG11-Scan','Confirm the scan scope before starting.'),(2,'AG11-Compare','Check both paths below the comparison players.')],
'health': [(2,'AG11-Health','Select the scope of the health check.'),(3,'AG11-Repair','Compare the original duration with the recoverable frame count.')],
'panorama': [(1,'camera','The four viewing modes and bookmark controls shown together in an isolated camera panel.'),(2,'AG09-Panorama','In Panorama, the on-screen prompt indicates that you can click to inspect a direction.')],
'quick': [(1,'Quick-Precision','The highlighted portion of the filmstrip is the current selection.'),(2,'Quick-Focus','Focus Trim shows the first and last frames together.')],
'media': [(2,'automatic','Automatic takes the timeline format from the first supported video.'),(3,'advanced','Expand Advanced Settings to check tracks, proxy generation and backups.'),(5,'browser','Browse preset categories or search by name.'),(6,'custom','Custom settings include picture size, frame rate and track counts.')],
'layout': [(1,'b59-3901dcc-guide','The guide appears just below the workspace strip.'),(3,'b59-8e760fb-compact','A compact layout gives more room to the picture and timeline.')],
'sources': [(1,'b59-8e760fb-media','The Media Library shows project sources and their details.'),(4,'Shelf-Dark','Use the numbered thumbnails to check scene order.')],
'scenes': [(1,'scenes','Choose the source before running the analysis.')],
'proxies': [(2,'proxies','The source list shows whether each clip uses its original or a proxy.')],
'edit': [(1,'b59-8e760fb-edit','Find Split above the timeline and align the playhead with the cut.')],
'cut': [(1,'b59-8e760fb-cut','The Cut workspace gives you a wider viewer above the timeline.')],
'tracks': [(1,'tracks','Select a track on the left to change its controls on the right.')],
'sequences': [(3,'sequences','Choose Landscape, Portrait or Square and verify the dimensions.')],
'assembly': [(1,'assembly','Use the three tabs to group clips, create a multicam sequence or switch angles.')],
'speed': [(1,'speed','A horizontal line shows a constant rate. The Ramp menu changes its shape.')],
'inspector': [(1,'inspector','Check the scope above Transform before changing multiple clips.')],
'transitions': [(1,'motion','The Cut menu selects the transition. The duration field is below it.')],
'effects': [(1,'b59-8e760fb-effects','Compare effect thumbnails on the same frame.')],
'color': [(1,'b59-8e760fb-color','The scopes and color wheels sit beside the viewer.')],
'titles': [(1,'titles','Use Add at Playhead for a title or Auto Captions for a transcript draft.')],
'recording': [(1,'voice','Check the input status above the preview before recording.'),(2,'sync','External Sync uses a reference clip and a separate recording.'),(4,'music','Choose when to start the music and whether to lower it under speech.')],
'audio': [(1,'b59-8e760fb-audio','Compare individual track levels and the master meter.'),(3,'duck','Choose separate voice and music tracks before previewing the reduction.')],
'projects': [(1,'80-projects','Select a saved project to inspect its versions and original media.')],
'portable': [(1,'portable','Check the required files and space before collecting your project.')],
'deliver': [(1,'b59-8e760fb-deliver','Choose a format in Deliver before opening Review Export.'),(2,'delivery','Review the range, output settings and destination before adding a job.')],
'queue': [(1,'80-queue','Completed jobs show verification status and a button to reveal the file.')],
'exchange': [(1,'b59-8e760fb-edit','Use Project at the top left to export timeline cuts.')],
'settings': [(1,'AG13-Settings-Dark','General contains playback controls, appearance and archiving preferences.')],
'shortcuts': [(2,'b59-8e760fb-edit','In, Out, Mark and Split appear above the Studio timeline.')],
}

# These pairs follow the task, independent of sidebar order.
related = {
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
beginner = set('first-trim first-movie player library review quick media layout edit projects deliver queue troubleshooting glossary settings shortcuts'.split())
advanced = set('assembly speed effects color exchange formats'.split())

shots.update({
    'first-trim': [
        (1,'home-quickEdit','Open Quick Edit from Home.'),
        (2,'quick-times','The two time fields select exactly five seconds.'),
        (3,'demo-quick','The gold outline covers the part you will keep.'),
        (4,'quick-export','Optional settings under Export Options control the format of the saved copy.')],
    'first-movie': [
        (1,'home-studio','Start a new project from the Studio section of Home.'),
        (2,'automatic','Your own project name, folder and preview will appear here.'),
        (3,'park-two-shots','The playhead is just before the cut from Wide.mp4 to Detail.mp4. The colored test patterns stand in for the two shots.'),
        (4,'b59-8e760fb-deliver','Select the sharing format before you review the movie.'),
        (4,'park-two-review','The two shots now make one ten-second movie.'),
        (5,'80-queue','Example of a finished batch. Find your own filename and check that it is verified.')],
    'social': [
        (1,'portrait','This Vertical HD example shows a tall project with a horizontal source. Choose Shorts & Reels for the exercise.'),
        (2,'inspector','Use the Image menu to change Fit to Fill.'),
        (3,'duck','Give the voice and music tracks separate roles.'),
        (4,'titles','Use Auto Captions or import timed text before choosing Burn into Movie.'),
        (5,'park-two-review','Check your own portrait dimensions here. This landscape example shows where to look.')],
    'troubleshooting': [
        (1,'home-cleanUp','Use Video Health under Clean Up to check the original file.'),
        (2,'proxies','Use Relink Offline Media by Folder to reconnect moved originals.'),
        (4,'tracks','Look for a locked track before moving clips.'),
        (8,'80-queue','Use the folder control beside a verified file to find it in Finder.'),
        (10,'80-projects','Choose the saved project to check available versions.')],
    'formats': [(2,'80-deliver-panel','This example selects ProRes 422 for a master.'),(3,'park-two-review','Compare the output summary with your delivery requirements.')],
    'glossary': [(2,'park-two-shots','The vertical playhead crosses the ruler, picture track and sound track.')],
})
shots['quick'] += [(4,'demo-crop','Choose an aspect ratio before moving the crop handles.'),
                   (5,'quick-ranges','Check the range order before saving a joined movie.'),
                   (7,'quick-export','Review the container, resolution and quality before applying settings.')]
shots['media'] += [(5,'search','Search by production type, such as Video Podcast.'),
                   (6,'invalid','The warning explains why Create Project is disabled for this frame size.'),
                   (7,'favorites','Star a preset to locate it in Favorites.'),
                   (9,'production','The Production category includes templates with named tracks.')]
shots['effects'] += [(4,'park-effects','Clip controls include the chroma key and mask tools.'),
                     (5,'demo-mask','A rectangular pixelation mask with adjustable edges and position.')]
shots['color'] += [(2,'demo-curves','Compare the original and the grade on a single frame.'),(3,'park-grade','Find Cinematic Looks above the three color wheels.')]
shots['titles'] += [(2,'demo-title','The example title is centered in the picture. Change its motion in the style controls.')]
shots['deliver'].append((1,'park-two-review','Review Export shows what will be written to disk.'))
shots['duplicates'].insert(0,(1,'home-cleanUp','Start a duplicate scan from Clean Up.'))
shots['edit'].append((3,'park-two-shots','The Match Frame command is above the ruler.'))

# Arrow tips are percentages of each unmodified screenshot. Direction points at the control.
pins = {
 'home-studio': [(23,54,'left','Studio'),(87,92,'down','New Project')],
 'home-quickEdit': [(23,44,'left','Quick Edit'),(62,52,'down','Choose Video')],
 'home-cleanUp': [(23,26,'left','Clean Up'),(56,50,'down','Find Duplicates'),(69,50,'down','Video Health')],
 'quick-times': [(26,41,'down','In · 2 seconds'),(74,41,'down','Out · 7 seconds'),(67,83,'right','Set Selection')],
 'demo-quick': [(29,73,'down','Selected frames'),(32,87,'down','Preview Selection'),(37,92,'down','Trim'),(89,93,'down','Export')],
 'quick-export': [(43,19,'up','Container'),(52,41,'down','Encoding quality'),(77,92,'right','Apply')],
 'quick-ranges': [(42,55,'right','Change range order'),(83,83,'down','Save Joined')],
 'demo-crop': [(49,34,'up','Aspect ratio'),(17,68,'down','Crop corner'),(82,90,'down','Apply to Preview')],
 'automatic': [(25,22,'up','Project name'),(24,38,'up','Automatic'),(28,94,'left','Storage choice'),(89,90,'down','Create Project')],
 'park-two-shots': [(15,5,'up','Project menu'),(64,71,'down','Playhead'),(66.3,84,'up','Join between shots'),(76,11,'up','Deliver')],
 'park-two-review': [(70,16,'up','Entire Sequence'),(69,34,'up','Output format'),(73,89,'down','Choose Destination'),(91,89,'down','Add to Queue')],
 'b59-8e760fb-deliver': [(76,11,'up','Deliver'),(68,34,'right','H.264 MP4'),(84,58,'down','Review Export')],
 '80-queue': [(80,40,'right','Verified'),(94,35,'down','Show in Finder')],
 'demo-title': [(59,8,'up','Add at Playhead'),(74,8,'up','Auto Captions'),(33,74,'down','Text keyframes'),(89,94,'down','Apply to Sequence')],
 'titles': [(59,8,'up','Add at Playhead'),(74,8,'up','Auto Captions'),(90,94,'down','Apply to Sequence')],
 'demo-curves': [(55,13,'up','Split comparison'),(36,37,'right','Comparison divider'),(76,85,'down','RGB curves')],
 'park-effects': [(40,12,'left','Add Chroma Key'),(73,17,'right','Add Mask'),(39,91,'left','Analyze and Stabilize')],
 'demo-mask': [(49,31,'down','Mask in the preview'),(33,53,'left','Add Key'),(59,88,'down','Feather')],
 'duck': [(49,31,'left','Voice track'),(45,42,'left','Music track'),(45,60,'up','Reduction')],
 'tracks': [(78,10,'up','Add a video track'),(89,10,'up','Add an audio track'),(81,18,'right','Lock')],
 'proxies': [(50,28,'right','Relink by folder'),(31,67,'left','Generate Proxy')],
 '80-deliver-panel': [(60,57,'down','ProRes 422'),(57,89,'down','Review Export')],
}
