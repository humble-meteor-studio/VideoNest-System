// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CoreImage
@testable import PlayerCore

@main @MainActor enum Check79 {
    static func check(_ ok: Bool,_ message: String) throws {
        if !ok { throw SequenceImport.Issue(message) }
    }
    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        do { try synthetic(); try await dog() }
        catch { print("FAIL",error);exit(1) }
    }
    static func synthetic() throws {
        let layer = PictureLayer(start:0,end:120,effect:.init(kind:.mono))
        let short = layer.trimmed79(startEdge:false,to:90,frame:5,duration:120)
            .trimmed79(startEdge:true,to:30,frame:5,duration:120)
        try check(short.start == 30 && short.end == 90 && layer.id == short.id && layer.effect == short.effect,"trim")
        try check(short.trimmed79(startEdge:true,to:120,frame:5,duration:120).start == 85,"crossing")
        try check(short.trimmed79(startEdge:false,to:0,frame:5,duration:120).end == 35,"crossing out")
        var pixels = [UInt8](repeating:0,count:36*32)
        for y in 4..<28 {
            for x in 4..<(y < 12 ? 28 : 12) { pixels[y*36+x] = 2 }
        }
        let box = ObjectMask79.extract(width:32,height:32,stride:36,pixels:pixels,pin:CGPoint(x:0.2,y:0.2))!
        try check(box.valid && box.width == 0.75 && box.height == 0.75,"source bounds")
        try check(ObjectMask79.extract(width:32,height:32,stride:36,pixels:pixels,pin:.zero) == nil,"background")
        let malformed = ObjectMask79(width:8,height:8,runs:Data([0,0,0,0,9,0]),pinX:0,pinY:0)
        try check(!malformed.valid,"invalid run")
        let context = CIContext()
        let white = CIImage(color:.white).cropped(to:CGRect(x:0,y:0,width:32,height:32))
        var mask = PictureMask(shape:.object79,effect:.cover,box:box)
        func red(_ image:CIImage,_ x:Int,_ top:Int) -> UInt8 {
            var sample = [UInt8](repeating:0,count:4)
            context.render(image,toBitmap:&sample,rowBytes:4,bounds:CGRect(x:x,y:31-top,width:1,height:1),
                           format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB))
            return sample[0]
        }
        let image = try mask.apply(to:white,source:0)
        try check(red(image,7,23)<8 && red(image,22,22)>247 && red(image,22,7)<8,"asymmetric matte orientation")
        mask.box.rotation79 = 90
        let rotated = try mask.apply(to:white,source:0)
        try check(red(rotated,7,23)>247 && red(rotated,22,22)<8,"clockwise rotation")
        mask.box.width = 0.375; mask.box.height = 0.375
        let resized = try mask.apply(to:white,source:0)
        try check(red(resized,22,22)>247 && red(resized,20,20)<8,"scale")
        print("PASS trim, bounds, geometry, malformed data, orientation, rotation, scale")
    }
    static func dog() async throws {
        let url = URL.currentDirectory()
        let src = try await NLEImport.scan(url.appending(path:"dog.mov"))
        let scale = NLETime.scale, start = scale*14
        var clip = NLEClip(sourceID:src.id,start:0,sourceIn:start,sourceOut:start+scale/2)
        var seq = NLESequence(name:"Mask",settings:.init(width:640,height:360),tracks:[.init(name:"V1",kind:.video,clips:[clip])])
        var project = NLEProject(sources:[src],sequences:[seq],activeSequenceID:seq.id)
        let engine = try NLEPicture(project,sequenceID:seq.id)
        let at = src.presentationTime(at:start)!
        var tracking = StudioMotion77()
        tracking.pin(CGPoint(x:0.4,y:0.35),at:at)
        tracking = try await engine.analyze77(clip,draft:tracking,camera:false,anchor:at,range:0...clip.sourceOut)
        let sample = PictureMask(shape:.object79,effect:.cover)
        let (motion,mask) = try await engine.outline79(clip,motion:tracking,mask:sample,range:0...clip.sourceOut)
        let contours = mask.keys.filter { $0.box.contour79 != nil }
        print("Contours",contours.count,"of",mask.keys.count,"warnings",motion.subject.filter(\.lost).count)
        try check(contours.count > 4 && Set(contours.map { $0.box.width }).count > 1,"scale follows subject")
        var applied = motion
        try applied.attach(mask,to:&clip)
        clip.motion77 = applied
        seq.tracks[0].clips[0] = clip
        project.sequences[0] = seq
        let store = NLEDocumentStore(directory:url.appending(path:"profile"))
        let file = url.appending(path:"masked.vnedit")
        _ = try store.save(project,to:file)
        let saved = try store.open(file).project
        try check(saved.sequences[0].tracks[0].clips[0].masks == [mask],"reopened contour")
        let preview = try await NLEPicture(saved,sequenceID:seq.id).frame(at:0)
        try NSBitmapImageRep(cgImage:preview).representation(using:.png,properties:[:])!.write(to:url.appending(path:"preview.png"))
        try await NLEWriter.write(saved,sequenceID:seq.id,to:url.appending(path:"dog79.mov"))
        print("PASS detected, reopened, previewed, exported")
    }
}
