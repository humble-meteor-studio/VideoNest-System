// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
struct RampEditor77: View {
    let value: Ramp77
    let clip: NLEClip
    let reverse: Bool
    var change: (Ramp77) -> Void
    @State private var selected = 0
    @State private var moving: Int?
    private var i: Int { min(selected,value.points.count-1) }
    private func binding<T>(_ path: WritableKeyPath<Ramp77,T>) -> Binding<T> {
        .init(get: { value[keyPath:path] }, set: { v in var copy = value; copy[keyPath:path] = v; change(copy) })
    }
    private func move(_ index: Int, _ x: Double, _ y: Double) {
        var copy = value
        let last = copy.points.count-1
        guard index <= last else { return }
        copy.points[index].y = max(0.05,min(1.95,y))
        if index > 0 && index < last {
            let low = copy.points[index-1].t+0.002, high = copy.points[index+1].t-0.002
            if low <= high { copy.points[index].t = min(high,max(low,x)) }
        }
        change(copy)
    }
    private func insert() {
        var r = value
        let gap = (1..<r.points.count).max { r.points[$0].t-r.points[$0-1].t < r.points[$1].t-r.points[$1-1].t } ?? 1
        let t = (r.points[gap].t+r.points[gap-1].t)/2
        let weight = r.evaluate(t).level
        r.points.insert(.init(t,weight),at:gap)
        selected = gap
        change(r)
    }
    private var graph: some View {
        GeometryReader { geo in
            let w = max(1,geo.size.width-14), h = geo.size.height-14
            ZStack(alignment:.topLeading) {
                Rectangle().fill(EditSurfaceStyle.base)
                Rectangle().fill(Color.white.opacity(0.08)).frame(width: w*(value.end-value.start)).offset(x: 7+w*value.start)
                Path { p in
                    for j in 0...128 {
                        let t = Double(j)/128
                        let pt = CGPoint(x:7+w*t,y:7+h*(1-value.evaluate(t).level/2))
                        if j == 0 { p.move(to:pt) } else { p.addLine(to:pt) }
                    }
                }.stroke(EditSurfaceStyle.accent,lineWidth:2)
                ForEach(value.points.indices,id:\.self) { j in
                    let point = value.points[j]
                    Circle().fill(j == i ? Color.white : EditSurfaceStyle.accent).frame(width:11,height:11)
                        .position(x:7+w*point.t,y:7+h*(1-point.y/2))
                }
            }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged { g in
                let t = (g.startLocation.x-7)/w
                let j = moving ?? value.points.indices.min { abs(value.points[$0].t-t) < abs(value.points[$1].t-t) } ?? 0
                moving = j
                selected = j
                if g.translation != .zero { move(j,(g.location.x-7)/w,2*(1-(g.location.y-7)/h)) }
            }.onEnded { _ in moving = nil })
        }.frame(height:100)
    }
    var body: some View {
        let p = value.points[i]
        let u = max(0,min(1,(p.t-value.start)/(value.end-value.start)))
        let span = Double(clip.sourceOut-clip.sourceIn)
        let location = reverse ? 1-value.progress(u) : value.progress(u)
        let source = clip.sourceIn + (Int64(exactly:(span*location).rounded(.down)) ?? 0)
        VStack(alignment:.leading,spacing:6) {
            graph
            Text("Source \(SequenceText.timestamp(source)) · \(String(format:"%.2f",value.rate(u)*span/Double(clip.duration)))×")
            Text("Fixed length \(SequenceText.timestamp(clip.duration)) · source marks follow speed. Timeline marks and adjacent clips stay put.")
            if value.start > 0 || value.end < 1 { Text("Highlighted section plays after trimming.") }
            HStack {
                Stepper("Point \(i+1)",value:$selected,in:0...value.points.count-1)
                Button("+") { insert() }.disabled(value.points.count == 24)
                Button("−") { var r = value; r.points.remove(at:i); selected = 0; change(r) }.disabled(i == 0 || i == value.points.count-1)
            }
            Slider(value:Binding(get:{p.y},set:{move(i,p.t,$0)}),in:0.05...1.95) { Text("Weight") }
            Toggle("Smooth curve",isOn:binding(\.smooth))
            Picker("Frames",selection:binding(\.method)) {
                ForEach(Ramp77.Method.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }
            if value.method == .flow {
                Text(clip.masks != nil ? "Masks active · using frame blending." : "Check crossing subjects. Unavailable flow falls back to frame blending.")
            }
            Slider(value:binding(\.blur),in:0...1) { Text("Motion blur") }
        }.font(.caption.monospacedDigit()).amberControl()
    }
}
