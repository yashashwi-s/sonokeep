import sharp from "sharp";
import { homedir } from "node:os";
import { join } from "node:path";

const media = process.argv[2] || join(homedir(), "Movies/SonoKeep - Yours/Source/media");
const shots = {
  reel: ["g5_04",1040,260,1440,912], tape:["h_01",1056,218,1360,872],
  disc:["i_01",1267,355,906,906], vinyl:["g5_03",576,240,1575,1000],
  rack:["k_05",0,0,2720,1105], map:["m_01",704,341,1550,1006],
  meters:["h_02"], eq:["k_03",47,176,2145,890], scope:["m_02"],
  compare:["l_02",0,133,2360,1654], rehearsal:["m_05"], flow:["l_04"],
  lines:["m_04"],folio:["m_06"],atlas:["l_03"],lyrics:["g5_07"],archive:["k_07"],
};
for(const [name,[file,left,top,width,height]] of Object.entries(shots)){
 const im=sharp(join(media,file+".png"));
 if(width)im.extract({left,top,width,height});
 await im.resize({width:1440,withoutEnlargement:true}).webp({quality:90}).toFile("public/studio/"+name+".webp");
}
