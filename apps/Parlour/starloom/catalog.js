/* Starloom - Real J2000 Star Catalog (140+ Bright Stars) & 16 Classic Constellations */
(function () {
 'use strict';
 /* Format: [id, name, raHours, decDeg, mag, bvColor, lightYears, tempK, conCode] */
 const RAW_STARS = [
  /* ORION (Ori) */
  ['betelgeuse', 'Betelgeuse', 5.9195, 7.4071, 0.42, 1.85, 548, 3600, 'Ori'],
  ['rigel', 'Rigel', 5.2423, -8.2016, 0.13, -0.03, 863, 12100, 'Ori'],
  ['bellatrix', 'Bellatrix', 5.4189, 6.3497, 1.64, -0.22, 250, 21800, 'Ori'],
  ['saiph', 'Saiph', 5.7959, -9.6696, 2.09, -0.17, 650, 26500, 'Ori'],
  ['alnitak', 'Alnitak', 5.6793, -1.9426, 1.77, -0.21, 1260, 29500, 'Ori'],
  ['alnilam', 'Alnilam', 5.6036, -1.2019, 1.69, -0.18, 2000, 27500, 'Ori'],
  ['mintaka', 'Mintaka', 5.5334, -0.2991, 2.23, -0.22, 1200, 29500, 'Ori'],
  ['meissa', 'Meissa', 5.5856, 9.9342, 3.33, -0.18, 1100, 35000, 'Ori'],
  ['hatysa', 'Hatysa', 5.5906, -5.9099, 2.77, -0.24, 1325, 32500, 'Ori'],
  /* URSA MAJOR (UMa) */
  ['dubhe', 'Dubhe', 11.0621, 61.7510, 1.79, 1.07, 123, 4660, 'UMa'],
  ['merak', 'Merak', 11.0307, 56.3824, 2.37, -0.02, 79, 9377, 'UMa'],
  ['phecda', 'Phecda', 11.8972, 53.6948, 2.44, 0.00, 83, 9355, 'UMa'],
  ['megrez', 'Megrez', 12.2570, 57.0326, 3.31, 0.08, 81, 9480, 'UMa'],
  ['alioth', 'Alioth', 12.9005, 55.9598, 1.77, -0.02, 83, 9020, 'UMa'],
  ['mizar', 'Mizar', 13.3988, 54.9254, 2.23, 0.02, 83, 9000, 'UMa'],
  ['alkaid', 'Alkaid', 13.7923, 49.3133, 1.86, -0.19, 104, 15540, 'UMa'],
  ['muscida', 'Muscida', 8.5042, 60.7182, 3.35, 0.84, 179, 5240, 'UMa'],
  ['talitha', 'Talitha', 8.9868, 48.0418, 3.14, 0.19, 47, 7380, 'UMa'],
  ['tania-aus', 'Tania Australis', 10.3722, 41.4995, 3.06, 1.59, 230, 3900, 'UMa'],
  ['alula-aus', 'Alula Australis', 11.3032, 31.5292, 3.79, 0.59, 29, 5900, 'UMa'],
  /* CASSIOPEIA (Cas) */
  ['caph', 'Caph', 0.1529, 59.1498, 2.27, 0.34, 55, 7079, 'Cas'],
  ['schedar', 'Schedar', 0.6751, 56.5373, 2.23, 1.17, 228, 4530, 'Cas'],
  ['gamma-cas', 'Tsih', 0.9451, 60.7167, 2.47, -0.15, 550, 25000, 'Cas'],
  ['ruchbah', 'Ruchbah', 1.4303, 60.2353, 2.68, 0.13, 99, 8400, 'Cas'],
  ['segin', 'Segin', 1.9066, 63.6701, 3.38, -0.15, 440, 15174, 'Cas'],
  /* CYGNUS (Cyg) */
  ['deneb', 'Deneb', 20.6905, 45.2803, 1.25, 0.09, 2615, 8525, 'Cyg'],
  ['sadr', 'Sadr', 20.3705, 40.2567, 2.23, 0.68, 1800, 5790, 'Cyg'],
  ['gienah-cyg', 'Aljanah', 20.7702, 33.9703, 2.48, 1.03, 73, 4710, 'Cyg'],
  ['fawaris', 'Fawaris', 19.7496, 45.1308, 2.87, -0.03, 165, 10150, 'Cyg'],
  ['albireo', 'Albireo', 19.5120, 27.9597, 3.08, 1.13, 430, 4270, 'Cyg'],
  ['zeta-cyg', 'Zeta Cygni', 21.2156, 30.2269, 3.21, 0.99, 143, 4910, 'Cyg'],
  ['iota-cyg', 'Iota Cygni', 19.4950, 51.7297, 3.76, 0.14, 121, 8200, 'Cyg'],
  /* LYRA (Lyr) */
  ['vega', 'Vega', 18.6156, 38.7837, 0.03, 0.00, 25, 9602, 'Lyr'],
  ['eps-lyr', 'Epsilon Lyrae', 18.7393, 39.6702, 4.67, 0.18, 162, 7900, 'Lyr'],
  ['zeta-lyr', 'Zeta Lyrae', 18.7462, 37.6051, 4.34, 0.19, 152, 8100, 'Lyr'],
  ['sheliak', 'Sheliak', 18.8347, 33.3627, 3.52, 0.00, 960, 13300, 'Lyr'],
  ['sulafat', 'Sulafat', 18.9824, 32.6896, 3.25, -0.05, 620, 10000, 'Lyr'],
  ['delta-lyr', 'Delta Lyrae', 18.9083, 36.8986, 4.22, 1.67, 740, 3420, 'Lyr'],
  /* SCORPIUS (Sco) */
  ['antares', 'Antares', 16.4901, -26.4320, 0.96, 1.83, 550, 3660, 'Sco'],
  ['dschubba', 'Dschubba', 16.0056, -22.6217, 2.29, -0.12, 444, 27400, 'Sco'],
  ['acrab', 'Acrab', 16.0906, -19.8055, 2.62, -0.07, 404, 28000, 'Sco'],
  ['fang', 'Fang', 15.9809, -26.1141, 2.89, -0.19, 590, 25200, 'Sco'],
  ['tau-sco', 'Paikauhale', 16.5981, -28.2160, 2.82, -0.25, 470, 31440, 'Sco'],
  ['larawag', 'Larawag', 16.8361, -34.2932, 2.29, 1.15, 64, 4560, 'Sco'],
  ['sargas', 'Sargas', 17.6220, -42.9978, 1.86, 0.40, 300, 7268, 'Sco'],
  ['shaula', 'Shaula', 17.5601, -37.1038, 1.62, -0.22, 570, 25000, 'Sco'],
  ['lesath', 'Lesath', 17.5127, -37.2958, 2.70, -0.22, 580, 22400, 'Sco'],
  ['girtab', 'Girtab', 17.7082, -39.0300, 2.41, -0.22, 480, 23400, 'Sco'],
  ['zeta-sco', 'Zeta Scorpii', 16.9099, -42.3611, 3.62, 1.36, 130, 4100, 'Sco'],
  /* LEO (Leo) */
  ['regulus', 'Regulus', 10.1395, 11.9672, 1.36, -0.11, 79, 12460, 'Leo'],
  ['algieba', 'Algieba', 10.3329, 19.8415, 2.01, 1.15, 130, 4470, 'Leo'],
  ['denebola', 'Denebola', 11.8177, 14.5721, 2.14, 0.09, 36, 8500, 'Leo'],
  ['zosma', 'Zosma', 11.2351, 20.5237, 2.56, 0.12, 58, 8296, 'Leo'],
  ['chertan', 'Chertan', 11.2373, 15.4296, 3.33, -0.01, 165, 9280, 'Leo'],
  ['adhafera', 'Adhafera', 10.2782, 23.4173, 3.44, 0.31, 274, 6792, 'Leo'],
  ['rasalas', 'Rasalas', 9.8794, 26.0070, 3.88, 1.22, 124, 4436, 'Leo'],
  ['algenubi', 'Algenubi', 9.7642, 23.7743, 2.98, 0.80, 247, 5300, 'Leo'],
  ['eta-leo', 'Eta Leonis', 10.1222, 16.7627, 3.48, -0.03, 1270, 9600, 'Leo'],
  /* TAURUS (Tau) */
  ['aldebaran', 'Aldebaran', 4.5987, 16.5093, 0.86, 1.54, 65, 3910, 'Tau'],
  ['elnath', 'Elnath', 5.4382, 28.6074, 1.65, -0.13, 134, 13824, 'Tau'],
  ['tianguan', 'Tianguan', 5.6274, 21.1425, 2.97, -0.19, 440, 19370, 'Tau'],
  ['ain', 'Ain', 4.4769, 19.1804, 3.53, 1.01, 147, 4901, 'Tau'],
  ['prima-hyadum', 'Prima Hyadum', 4.3299, 15.6276, 3.65, 0.99, 154, 4965, 'Tau'],
  ['alcyone', 'Alcyone (Pleiades)', 3.7914, 24.1051, 2.87, -0.09, 440, 12258, 'Tau'],
  ['lambda-tau', 'Lambda Tauri', 4.0112, 12.4903, 3.41, -0.12, 480, 18700, 'Tau'],
  ['omicron-tau', 'Omicron Tauri', 3.4136, 9.0289, 3.61, 0.89, 212, 5130, 'Tau'],
  /* GEMINI (Gem) */
  ['pollux', 'Pollux', 7.7553, 28.0262, 1.14, 1.00, 34, 4666, 'Gem'],
  ['castor', 'Castor', 7.5767, 31.8883, 1.58, 0.03, 51, 10286, 'Gem'],
  ['alhena', 'Alhena', 6.6285, 16.3993, 1.93, 0.00, 109, 9260, 'Gem'],
  ['wasat', 'Wasat', 7.3355, 21.9823, 3.53, 0.34, 60, 6900, 'Gem'],
  ['mebsuta', 'Mebsuta', 6.7322, 25.1311, 3.06, 1.40, 840, 4662, 'Gem'],
  ['tejat', 'Tejat', 6.3827, 22.5136, 2.87, 1.64, 232, 3773, 'Gem'],
  ['mekbuda', 'Mekbuda', 7.0685, 20.5703, 3.79, 0.79, 1200, 5500, 'Gem'],
  ['alzirr', 'Alzirr', 6.7547, 12.8956, 3.35, 0.43, 59, 6464, 'Gem'],
  /* PERSEUS (Per) */
  ['mirfak', 'Mirfak', 3.4054, 49.8612, 1.79, 0.48, 510, 6350, 'Per'],
  ['algol', 'Algol', 3.1361, 40.9556, 2.12, -0.05, 90, 13000, 'Per'],
  ['delta-per', 'Delta Persei', 3.7153, 47.7876, 3.01, -0.13, 520, 14890, 'Per'],
  ['eps-per', 'Epsilon Persei', 3.9643, 40.0102, 2.89, -0.18, 640, 26500, 'Per'],
  ['zeta-per', 'Zeta Persei', 3.9024, 31.8836, 2.85, 0.12, 750, 20800, 'Per'],
  ['gamma-per', 'Gamma Persei', 3.0799, 53.5064, 2.93, 0.70, 243, 5170, 'Per'],
  ['eta-per', 'Miram', 2.8449, 55.8955, 3.76, 1.69, 880, 4160, 'Per'],
  ['rho-per', 'Gorgonea Tertia', 3.0865, 38.8403, 3.39, 1.65, 308, 3460, 'Per'],
  /* PEGASUS (Peg) */
  ['enif', 'Enif', 21.7364, 9.8750, 2.38, 1.52, 690, 4337, 'Peg'],
  ['scheat', 'Scheat', 23.0629, 28.0828, 2.42, 1.67, 196, 3689, 'Peg'],
  ['markab', 'Markab', 23.0793, 15.2053, 2.49, -0.04, 133, 9765, 'Peg'],
  ['algenib', 'Algenib', 0.2206, 15.1836, 2.83, -0.23, 390, 21179, 'Peg'],
  ['alpheratz', 'Alpheratz', 0.1398, 29.0904, 2.06, -0.11, 97, 13800, 'And'],
  ['homam', 'Homam', 22.6912, 10.8314, 3.41, -0.09, 204, 11190, 'Peg'],
  ['matar', 'Matar', 22.7168, 30.2212, 2.95, 0.86, 167, 5100, 'Peg'],
  ['baham', 'Biham', 22.1704, 6.1979, 3.53, 0.08, 92, 8500, 'Peg'],
  /* AQUILA (Aql) */
  ['altair', 'Altair', 19.8464, 8.8683, 0.76, 0.22, 17, 7670, 'Aql'],
  ['tarazed', 'Tarazed', 19.7710, 10.6133, 2.72, 1.52, 395, 4210, 'Aql'],
  ['alshain', 'Alshain', 19.9219, 6.4068, 3.71, 0.86, 45, 5100, 'Aql'],
  ['okab', 'Okab', 19.0902, 13.8635, 2.99, 0.01, 83, 9620, 'Aql'],
  ['delta-aql', 'Delta Aquilae', 19.4249, 3.1148, 3.36, 0.32, 51, 7016, 'Aql'],
  ['theta-aql', 'Theta Aquilae', 20.1884, -0.8215, 3.24, -0.07, 286, 10800, 'Aql'],
  ['lambda-aql', 'Lambda Aquilae', 19.1041, -4.8826, 3.43, -0.09, 125, 11780, 'Aql'],
  /* DRACO (Dra) */
  ['eltanin', 'Eltanin', 17.9434, 51.4889, 2.24, 1.52, 154, 3930, 'Dra'],
  ['rastaban', 'Rastaban', 17.5072, 52.3014, 2.79, 0.98, 380, 5160, 'Dra'],
  ['kuma', 'Kuma', 17.5370, 55.1841, 4.10, 0.26, 99, 7300, 'Dra'],
  ['grumium', 'Grumium', 17.8920, 56.8726, 3.75, 1.18, 113, 4445, 'Dra'],
  ['altais', 'Altais', 19.2090, 67.6615, 3.07, 1.00, 97, 4820, 'Dra'],
  ['aldhibah', 'Aldhibah', 17.1463, 65.7147, 3.17, -0.12, 330, 12900, 'Dra'],
  ['athebyne', 'Athebyne', 16.3998, 61.5142, 2.73, 0.91, 92, 5055, 'Dra'],
  ['thuban', 'Thuban', 14.0731, 64.3758, 3.65, -0.05, 303, 10100, 'Dra'],
  ['kappadra', 'Kappa Draconis', 12.5581, 69.7882, 3.87, -0.13, 490, 14000, 'Dra'],
  ['giausar', 'Giausar', 11.5233, 69.3311, 3.84, 1.62, 333, 3989, 'Dra'],
  /* AURIGA (Aur) */
  ['capella', 'Capella', 5.2782, 45.9980, 0.08, 0.80, 43, 4970, 'Aur'],
  ['menkalinan', 'Menkalinan', 5.9921, 44.9474, 1.90, 0.03, 81, 9350, 'Aur'],
  ['mahasim', 'Mahasim', 5.9951, 37.2126, 2.65, -0.08, 166, 10200, 'Aur'],
  ['hassaleh', 'Hassaleh', 4.9499, 33.1661, 2.69, 1.53, 494, 4160, 'Aur'],
  ['almaaz', 'Almaaz', 5.0329, 43.8233, 3.03, 0.54, 2000, 7750, 'Aur'],
  /* BOOTES (Boo) */
  ['arcturus', 'Arcturus', 14.2610, 19.1824, -0.05, 1.23, 37, 4286, 'Boo'],
  ['izar', 'Izar', 14.7498, 27.0742, 2.37, 0.97, 203, 4550, 'Boo'],
  ['muphrid', 'Muphrid', 13.9114, 18.3977, 2.68, 0.58, 37, 6100, 'Boo'],
  ['seginus', 'Seginus', 14.5345, 38.3083, 3.04, 0.19, 87, 7800, 'Boo'],
  ['nekkar', 'Nekkar', 15.0322, 40.3906, 3.49, 0.97, 225, 4932, 'Boo'],
  ['delta-boo', 'Princeps', 15.2583, 33.3148, 3.46, 0.95, 122, 4847, 'Boo'],
  ['rho-boo', 'Rho Bootis', 14.5309, 30.3714, 3.57, 1.29, 160, 4400, 'Boo'],
  /* CANIS MAJOR (CMa) */
  ['sirius', 'Sirius', 6.7525, -16.7161, -1.46, 0.00, 8.6, 9940, 'CMa'],
  ['adhara', 'Adhara', 6.9771, -28.9721, 1.50, -0.21, 430, 22200, 'CMa'],
  ['wezen', 'Wezen', 7.1398, -26.3932, 1.83, 0.67, 1600, 6390, 'CMa'],
  ['mirzam', 'Mirzam', 6.3783, -17.9559, 1.98, -0.24, 500, 23150, 'CMa'],
  ['aludra', 'Aludra', 7.4016, -29.3031, 2.45, -0.08, 2000, 15000, 'CMa'],
  ['muliphein', 'Muliphein', 7.0626, -15.6333, 4.11, -0.11, 440, 13600, 'CMa'],
  ['furud', 'Furud', 6.3384, -30.0634, 3.02, -0.19, 362, 18700, 'CMa'],
  /* FAMOUS FIELD & NAVIGATION STARS (Polaris, Procyon, Spica, Fomalhaut, etc.) */
  ['polaris', 'Polaris', 2.5303, 89.2641, 1.98, 0.60, 433, 6015, 'UMi'],
  ['kochab', 'Kochab', 14.8451, 74.1555, 2.07, 1.47, 131, 4030, 'UMi'],
  ['pherkad', 'Pherkad', 15.3455, 71.8340, 3.00, 0.05, 487, 8280, 'UMi'],
  ['procyon', 'Procyon', 7.6550, 5.2250, 0.34, 0.42, 11.5, 6530, 'CMi'],
  ['spica', 'Spica', 13.4199, -11.1613, 0.97, -0.23, 250, 25300, 'Vir'],
  ['fomalhaut', 'Fomalhaut', 22.9608, -29.6222, 1.16, 0.09, 25, 8590, 'PsA'],
  ['alderamin', 'Alderamin', 21.3096, 62.5856, 2.45, 0.22, 49, 7740, 'Cep'],
  ['hamal', 'Hamal', 2.1196, 23.4624, 2.00, 1.15, 66, 4480, 'Ari'],
  ['diphda', 'Diphda', 0.7265, -17.9866, 2.04, 1.02, 96, 4797, 'Cet'],
  ['mirach', 'Mirach', 1.1622, 35.6206, 2.05, 1.58, 197, 3842, 'And'],
  ['almach', 'Almach', 2.0650, 42.3297, 2.10, 1.20, 355, 4500, 'And'],
  ['alphard', 'Alphard', 9.4598, -8.6586, 1.98, 1.44, 177, 4120, 'Hya'],
  ['rasalhague', 'Rasalhague', 17.5822, 12.5600, 2.08, 0.15, 49, 8000, 'Oph'],
  ['alphecca', 'Alphecca', 15.5781, 26.7147, 2.22, -0.02, 75, 9700, 'CrB'],
  ['kaus-aus', 'Kaus Australis', 18.4029, -34.3846, 1.79, -0.03, 143, 9960, 'Sgr'],
  ['nunki', 'Nunki', 18.9211, -26.2967, 2.05, -0.20, 228, 18890, 'Sgr'],
  ['cor-caroli', 'Cor Caroli', 12.9338, 38.3184, 2.89, -0.12, 110, 11600, 'CVn'],
  ['vindemiatrix', 'Vindemiatrix', 13.0363, 10.9591, 2.85, 0.94, 110, 5086, 'Vir'],
  ['porrima', 'Porrima', 12.6943, -1.4494, 2.74, 0.36, 38, 7100, 'Vir'],
  ['sabik', 'Sabik', 17.1730, -15.7249, 2.43, 0.06, 88, 8900, 'Oph'],
  ['zubenelgenubi', 'Zubenelgenubi', 14.8480, -16.0418, 2.75, 0.15, 76, 8190, 'Lib'],
  ['zubeneschamali', 'Zubeneschamali', 15.2834, -9.3829, 2.61, -0.11, 185, 12300, 'Lib'],
  ['menkar', 'Menkar', 3.0380, 4.0897, 2.54, 1.64, 249, 3795, 'Cet'],
  ['unukalhai', 'Unukalhai', 15.7378, 6.4256, 2.63, 1.17, 74, 4498, 'Ser'],
  ['sheratan', 'Sheratan', 1.9107, 20.8080, 2.64, 0.13, 60, 9000, 'Ari'],
  ['gienah-crv', 'Gienah', 12.2634, -17.5419, 2.58, -0.11, 154, 12000, 'Crv'],
  ['algorab', 'Algorab', 12.4977, -16.5154, 2.94, -0.05, 87, 10400, 'Crv'],
  ['cebalrai', 'Cebalrai', 17.7245, 4.5673, 2.76, 1.16, 82, 4467, 'Oph'],
  ['kornephoros', 'Kornephoros', 16.5037, 21.4896, 2.78, 0.94, 139, 4887, 'Her'],
  ['rasalgethi', 'Rasalgethi', 17.2441, 14.3903, 3.31, 1.44, 360, 3293, 'Her'],
  ['arnab', 'Arneb', 5.5455, -17.8223, 2.58, 0.21, 2200, 6850, 'Lep'],
  ['nihal', 'Nihal', 5.4708, -20.7594, 2.81, 0.82, 160, 5450, 'Lep'],
  ['deneb-algedi', 'Deneb Algedi', 21.7840, -16.1273, 2.85, 0.29, 39, 7301, 'Cap'],
  ['sadalsuud', 'Sadalsuud', 21.5260, -5.5712, 2.90, 0.83, 540, 5608, 'Aqr'],
  ['sadalmelik', 'Sadalmelik', 22.0964, -0.3198, 2.95, 0.98, 520, 5210, 'Aqr'],
  ['cursa', 'Cursa', 5.1308, -5.0864, 2.78, 0.13, 89, 8104, 'Eri'],
  ['zaurak', 'Zaurak', 3.9672, -13.5085, 2.97, 1.59, 203, 3811, 'Eri'],
  ['alrescha', 'Alrescha', 2.0340, 2.7637, 3.82, 0.02, 151, 9500, 'Psc'],
  ['acubens', 'Acubens', 8.9746, 11.8577, 4.26, 0.14, 174, 8200, 'Cnc']
 ];
 const STARS = RAW_STARS.map(function (s) {
  return {
   id: s[0],
   name: s[1],
   ra: s[2],
   dec: s[3],
   mag: s[4],
   bv: s[5],
   ly: s[6],
   temp: s[7],
   con: s[8]
  };
 });
 const STAR_MAP = {};
 STARS.forEach(function (st) {
  STAR_MAP[st.id] = st;
 });
 /* 16 Classic Northern & Zodiac Constellations
 * Each art curve is an array of [raHours, decDeg] points forming a delicate
 * ink-and-gold celestial ornament anchored in true sky coordinates!
 */
 const CONSTELLATIONS = [
  {
   id: 'orion',
   name: 'Orion',
   meaning: 'The Hunter',
   season: 'Winter Sky',
   bestMonth: 'January',
   bestMonthNum: 1,
   brightest: { name: 'Rigel', mag: 0.13, ly: '863 ly', color: 'Blue-white supergiant', temp: '12,100 K' },
   edges: [
    ['betelgeuse', 'meissa'],
    ['meissa', 'bellatrix'],
    ['betelgeuse', 'alnitak'],
    ['bellatrix', 'mintaka'],
    ['mintaka', 'alnilam'],
    ['alnilam', 'alnitak'],
    ['alnitak', 'saiph'],
    ['mintaka', 'rigel'],
    ['alnilam', 'hatysa']
   ],
   art: [
    /* Hunter's curved shield bow west of Bellatrix */
    [[5.15, 11.2], [4.95, 7.2], [4.92, 3.0], [5.05, -0.8]],
    /* Raised club arch above Betelgeuse */
    [[5.92, 7.4], [6.15, 11.6], [6.08, 15.2], [5.85, 14.5]],
    /* Celestial sash arc across the belt */
    [[5.35, 0.5], [5.60, -1.2], [5.85, -2.8]]
   ],
   hop: 'Wait for dusk in autumn or winter and look south. Spot three bright blue-white stars lined up in a crisp, evenly spaced row: Orion\'s Belt. Above the left side glows rusty-orange Betelgeuse; below the right side blazes blue-white Rigel.',
   myth: 'Ancient sailors across the Mediterranean watched Orion stride into the winter sky as a sign that stormy seas had arrived. In Greek tales, he was a giant hunter who boasted he could out-track any creature on Earth until Artemis placed him among the stars, forever facing the charging horns of Taurus while his faithful hound Sirius trots at his heels. Every star in his belt is a supergiant tens of thousands of times brighter than our Sun.'
  },
  {
   id: 'ursa-major',
   name: 'Ursa Major',
   meaning: 'The Great Bear & Big Dipper',
   season: 'Circumpolar (Spring Peak)',
   bestMonth: 'April',
   bestMonthNum: 4,
   brightest: { name: 'Alioth', mag: 1.77, ly: '83 ly', color: 'Blue-white', temp: '9,020 K' },
   edges: [
    ['alkaid', 'mizar'],
    ['mizar', 'alioth'],
    ['alioth', 'megrez'],
    ['megrez', 'dubhe'],
    ['dubhe', 'merak'],
    ['merak', 'phecda'],
    ['phecda', 'megrez'],
    ['dubhe', 'muscida'],
    ['merak', 'tania-aus']
   ],
   art: [
    /* Gentle bear back & ear crest over Dubhe to Muscida */
    [[13.79, 49.3], [12.5, 61.5], [10.4, 65.2], [8.5, 60.7]],
    /* Bear chest & forepaw contour */
    [[8.5, 60.7], [8.4, 53.5], [9.0, 48.0], [10.37, 41.5]]
   ],
   hop: 'Look north any clear night of the year. The seven bright stars of the Big Dipper form a giant ladle. Follow the two front stars of the bowl (Merak up through Dubhe) five times their distance to land straight on Polaris, the North Star.',
   myth: 'Long before compasses existed, travelers used the Great Bear as a clock and a signpost because it circles the pole without ever setting in northern latitudes. Many traditions saw a bear pursued across the sky by three hunters, while frontier families along the Underground Railroad sang of "Follow the Drinking Gourd" to guide their steps northward under cover of night. Look closely at Mizar in the bend of the handle: sharp eyes can spot its tiny partner Alcor right beside it.'
  },
  {
   id: 'cassiopeia',
   name: 'Cassiopeia',
   meaning: 'The Queen on Her Throne',
   season: 'Circumpolar (Autumn Peak)',
   bestMonth: 'November',
   bestMonthNum: 11,
   brightest: { name: 'Schedar', mag: 2.23, ly: '228 ly', color: 'Warm orange giant', temp: '4,530 K' },
   edges: [
    ['caph', 'schedar'],
    ['schedar', 'gamma-cas'],
    ['gamma-cas', 'ruchbah'],
    ['ruchbah', 'segin']
   ],
   art: [
    /* Royal crown filigree arching across the W peaks */
    [[0.0, 61.5], [0.42, 64.5], [0.95, 65.8], [1.55, 65.5], [2.05, 65.5]],
    /* Throne seat curve beneath the W */
    [[0.15, 56.5], [0.95, 54.0], [1.80, 56.5]]
   ],
   hop: 'Start at the Big Dipper, jump straight through Polaris, and keep going the exact same distance on the opposite side of the North Star. There sits Cassiopeia\'s unmistakable glowing W (or M when it rides high overhead in November!).',
   myth: 'In old Mediterranean myth, Queen Cassiopeia boasted that she and her daughter Andromeda outshone the sea nymphs, so Poseidon chained her jeweled throne to the northern sky where she spins upside down half the night to teach her humility. Because Cassiopeia sits directly inside the glowing river of the Milky Way, scanning her W with ordinary binoculars reveals dozens of sparkling open star clusters.'
  },
  {
   id: 'cygnus',
   name: 'Cygnus',
   meaning: 'The Swan & Northern Cross',
   season: 'Summer & Autumn Sky',
   bestMonth: 'September',
   bestMonthNum: 9,
   brightest: { name: 'Deneb', mag: 1.25, ly: '2,615 ly', color: 'Luminous white supergiant', temp: '8,525 K' },
   edges: [
    ['deneb', 'sadr'],
    ['sadr', 'albireo'],
    ['fawaris', 'sadr'],
    ['sadr', 'gienah-cyg'],
    ['fawaris', 'iota-cyg'],
    ['gienah-cyg', 'zeta-cyg']
   ],
   art: [
    /* Sweeping swan wingtips */
    [[19.45, 52.0], [20.1, 47.0], [20.69, 45.3], [21.1, 38.0], [21.25, 30.2]],
    /* Feathered tail fan behind Deneb */
    [[20.55, 47.8], [20.69, 45.3], [20.92, 47.2]]
   ],
   hop: 'Find the giant Summer Triangle high overhead from July through November. Deneb is its northernmost bright corner, marking the Swan\'s tail. From Deneb, follow a crisp cross flying straight down the glowing Milky Way toward Albireo.',
   myth: 'Cygnus glides down the bright summer river of the Milky Way with wings stretched wide across twenty degrees of sky. At its beak gleams Albireo, one of astronomy\'s favorite surprises: through even a small backyard telescope, it splits into a sapphire-blue star nestled beside a golden-amber twin. Meanwhile, tail star Deneb is one of the most luminous stars visible to the naked eye, shining roughly 200,000 times brighter than our Sun.'
  },
  {
   id: 'lyra',
   name: 'Lyra',
   meaning: 'The Celestial Harp',
   season: 'Summer Sky',
   bestMonth: 'August',
   bestMonthNum: 8,
   brightest: { name: 'Vega', mag: 0.03, ly: '25 ly', color: 'Crisp blue-white', temp: '9,602 K' },
   edges: [
    ['vega', 'eps-lyr'],
    ['vega', 'zeta-lyr'],
    ['zeta-lyr', 'delta-lyr'],
    ['zeta-lyr', 'sheliak'],
    ['sheliak', 'sulafat'],
    ['sulafat', 'delta-lyr']
   ],
   art: [
    /* Classical lyre curved horns & soundbox */
    [[18.55, 39.2], [18.42, 35.8], [18.62, 32.5], [18.98, 32.4], [19.16, 35.8], [19.00, 39.2]],
    /* Harp strings inside the parallelogram */
    [[18.78, 37.3], [18.88, 33.1]],
    [[18.86, 37.0], [18.94, 32.9]]
   ],
   hop: 'Look almost straight overhead on warm summer evenings (or west in late autumn) for Vega, the blazing blue-white jewel of the Summer Triangle. Hanging right underneath Vega is a neat little tilted parallelogram of four stars: the harp\'s frame.',
   myth: 'Legend tells that Orpheus played a golden lyre so sweetly that rivers paused to listen and wild stones softened at his feet. When his music ended on Earth, the harp rose into the summer heavens. Vega is so close at just 25 light-years away that the light reaching your eyes tonight left the star around the turn of the millennium. In about 12,000 years, Earth\'s slow wobble will make Vega our new North Star.'
  },
  {
   id: 'scorpius',
   name: 'Scorpius',
   meaning: 'The Scorpion',
   season: 'Summer Sky',
   bestMonth: 'July',
   bestMonthNum: 7,
   brightest: { name: 'Antares', mag: 0.96, ly: '550 ly', color: 'Deep red supergiant', temp: '3,660 K' },
   edges: [
    ['acrab', 'dschubba'],
    ['dschubba', 'fang'],
    ['dschubba', 'antares'],
    ['antares', 'tau-sco'],
    ['tau-sco', 'larawag'],
    ['larawag', 'zeta-sco'],
    ['zeta-sco', 'sargas'],
    ['sargas', 'girtab'],
    ['girtab', 'shaula'],
    ['shaula', 'lesath']
   ],
   art: [
    /* Curved scorpion pincer arcs */
    [[16.09, -19.8], [15.72, -18.5], [15.55, -21.0]],
    [[15.98, -26.1], [15.65, -27.5], [15.55, -25.2]],
    /* Stinger flourish past Shaula */
    [[17.56, -37.1], [17.35, -35.8], [17.15, -36.8]]
   ],
   hop: 'On July nights, look low along the southern horizon for a fiery red star that looks just like Mars: that is Antares, the Scorpion\'s heart. From Antares, trace a sweeping fishhook curve plunging south and curling up to twin stinger stars Shaula and Lesath.',
   myth: 'Polynesian wayfinders knew this gleaming hook as Maui\'s Fishhook, the magical bone hook used to pull islands up from the ocean floor. Greek storytellers saw the scorpion sent to humble Orion, placed on the opposite side of the sky so the two rivals never share the night: as Scorpius rises in the east, Orion slips beneath the western horizon. Antares means "rival of Mars" because of its glowing ember hue.'
  },
  {
   id: 'leo',
   name: 'Leo',
   meaning: 'The Lion',
   season: 'Spring Sky',
   bestMonth: 'April',
   bestMonthNum: 4,
   brightest: { name: 'Regulus', mag: 1.36, ly: '79 ly', color: 'Blue-white', temp: '12,460 K' },
   edges: [
    ['regulus', 'eta-leo'],
    ['eta-leo', 'algieba'],
    ['algieba', 'adhafera'],
    ['adhafera', 'rasalas'],
    ['rasalas', 'algenubi'],
    ['algieba', 'zosma'],
    ['zosma', 'denebola'],
    ['denebola', 'chertan'],
    ['chertan', 'regulus']
   ],
   art: [
    /* Flowing lion mane crest behind the Sickle */
    [[9.76, 23.8], [9.55, 27.5], [10.15, 28.2], [10.65, 24.5]],
    /* Tufted tail sweep past Denebola */
    [[11.82, 14.6], [12.15, 16.0], [12.32, 15.2]]
   ],
   hop: 'Find the Big Dipper high overhead in spring. Instead of going up from the bowl toward Polaris, drop straight DOWN through the bottom of the bowl ("a hole in the Dipper spills water onto Leo\'s back") and you land squarely on the Lion\'s bright backwards question mark.',
   myth: 'Leo is one of the oldest constellations recognized by humankind, carved into Mesopotamian boundary stones more than four thousand years ago. Its heart star, Regulus, means "Little King" in Latin and spins so rapidly that it bulges noticeably at its equator. Follow the Lion\'s backwards question-mark head to its triangular hindquarters ending in Denebola, and you can easily picture a sphinx-like lion resting along the springtime southern sky.'
  },
  {
   id: 'taurus',
   name: 'Taurus',
   meaning: 'The Bull & The Seven Sisters',
   season: 'Winter Sky',
   bestMonth: 'January',
   bestMonthNum: 1,
   brightest: { name: 'Aldebaran', mag: 0.86, ly: '65 ly', color: 'Amber-orange giant', temp: '3,910 K' },
   edges: [
    ['elnath', 'ain'],
    ['ain', 'prima-hyadum'],
    ['prima-hyadum', 'aldebaran'],
    ['aldebaran', 'tianguan'],
    ['prima-hyadum', 'lambda-tau'],
    ['lambda-tau', 'omicron-tau'],
    ['ain', 'alcyone']
   ],
   art: [
    /* Sweeping outer bull horns */
    [[4.50, 20.5], [5.05, 25.0], [5.44, 28.6]],
    [[4.68, 16.5], [5.18, 18.8], [5.63, 21.1]],
    /* Tiny halo around the Pleiades cluster */
    [[3.68, 24.1], [3.79, 25.4], [3.90, 24.1], [3.79, 22.8], [3.68, 24.1]]
   ],
   hop: 'Find Orion\'s Belt and draw a straight line up and to the right. You will run straight into fiery orange Aldebaran sitting inside a crisp V-shaped cluster of stars (the Hyades), the Bull\'s face. Keep going a bit further along the same line to spot the sparkling jewel box of the Pleiades!',
   myth: 'High on the Bull\'s shoulder rides the Pleiades, or Seven Sisters, a miniature dipper of hot young blue stars cherished by cultures on every continent. In Japan they are called Subaru, and in New Zealand their winter dawn rising marks Matariki, the Maori New Year. Orange Aldebaran only appears to belong to the V-shaped Hyades face; it actually sits halfway closer to Earth, photobombing the distant star cluster behind it.'
  },
  {
   id: 'gemini',
   name: 'Gemini',
   meaning: 'The Twins',
   season: 'Winter & Spring Sky',
   bestMonth: 'February',
   bestMonthNum: 2,
   brightest: { name: 'Pollux', mag: 1.14, ly: '34 ly', color: 'Golden-orange giant', temp: '4,666 K' },
   edges: [
    ['castor', 'pollux'],
    ['castor', 'mebsuta'],
    ['mebsuta', 'tejat'],
    ['pollux', 'wasat'],
    ['wasat', 'mekbuda'],
    ['mekbuda', 'alhena'],
    ['wasat', 'alzirr']
   ],
   art: [
    /* Twin laurel crowns above Castor and Pollux */
    [[7.42, 33.2], [7.58, 34.4], [7.74, 33.2]],
    [[7.62, 29.4], [7.78, 30.6], [7.94, 29.4]]
   ],
   hop: 'Draw a diagonal line from blue-white Rigel in Orion\'s foot, right through red Betelgeuse in his shoulder, and keep going the same distance northeast. You will arrive directly at twin bright stars side by side: white Castor and warm golden Pollux.',
   myth: 'Castor and Pollux were inseparable twin brothers who sailed aboard the Argo and protected mariners caught in sudden squalls. Even their stars tell a tale of brotherhood: Pollux is a single warm golden giant orbited by a confirmed exoplanet, while Castor is actually a bustling family of six stars orbiting one another in a hidden gravitational dance. Every December, the dazzling Geminid meteor shower appears to stream right out of Castor\'s neighborhood.'
  },
  {
   id: 'perseus',
   name: 'Perseus',
   meaning: 'The Hero',
   season: 'Autumn & Winter Sky',
   bestMonth: 'December',
   bestMonthNum: 12,
   brightest: { name: 'Mirfak', mag: 1.79, ly: '510 ly', color: 'Yellow-white supergiant', temp: '6,350 K' },
   edges: [
    ['eta-per', 'gamma-per'],
    ['gamma-per', 'mirfak'],
    ['mirfak', 'delta-per'],
    ['delta-per', 'eps-per'],
    ['eps-per', 'zeta-per'],
    ['mirfak', 'algol'],
    ['algol', 'rho-per']
   ],
   art: [
    /* Hero's curved crest & cloak sweep */
    [[2.84, 55.9], [3.25, 57.0], [3.68, 52.5]],
    /* Gorgon's shield ring around blinking Algol */
    [[2.98, 40.9], [3.14, 42.8], [3.30, 40.9], [3.14, 39.0], [2.98, 40.9]]
   ],
   hop: 'Locate Cassiopeia\'s bright W in the autumn or winter sky, then drop down along the Milky Way toward the Pleiades. Halfway between them curves a graceful arc of stars led by bright Mirfak, with famous blinking Algol tucked just to its right.',
   myth: 'Perseus holds a star that startled sky-watchers thousands of years ago: Algol, the "Demon Star." Every 2 days and 21 hours, Algol noticeably dims for ten hours before brightening again, because a dimmer companion star passes directly in front of its brighter partner like a clockwork eclipse. Each August, Earth sweeps through dust left by Comet Swift-Tuttle, lighting up the warm summer nights with the Perseid meteor shower.'
  },
  {
   id: 'pegasus',
   name: 'Pegasus',
   meaning: 'The Winged Horse',
   season: 'Autumn Sky',
   bestMonth: 'October',
   bestMonthNum: 10,
   brightest: { name: 'Enif', mag: 2.38, ly: '690 ly', color: 'Orange supergiant', temp: '4,337 K' },
   edges: [
    ['markab', 'scheat'],
    ['scheat', 'alpheratz'],
    ['alpheratz', 'algenib'],
    ['algenib', 'markab'],
    ['markab', 'homam'],
    ['homam', 'baham'],
    ['baham', 'enif'],
    ['scheat', 'matar']
   ],
   art: [
    /* Winged arc soaring above the Great Square */
    [[23.06, 28.1], [23.60, 32.5], [0.14, 29.1]],
    /* Galloping foreleg curve from Scheat through Matar */
    [[23.06, 28.1], [22.72, 30.2], [22.25, 31.8]]
   ],
   hop: 'In autumn, look high in the south for a huge, clean hollow diamond or square of four evenly matched stars: the Great Square of Pegasus. It is wide enough to hold your clenched fist at arm\'s length, and its eastern edge points straight toward the Andromeda Galaxy.',
   myth: 'In Greek legend, Pegasus sprang forth with silver wings and struck Mount Helicon with his hoof, opening the spring of inspiration for poets and musicians. Even though the Great Square looks almost empty inside under city skies, stargazers use it as a dark-sky clarity gauge: counting how many faint stars you can spot inside the Square tells you how crystal-clear your rural night sky really is.'
  },
  {
   id: 'aquila',
   name: 'Aquila',
   meaning: 'The Eagle',
   season: 'Summer & Autumn Sky',
   bestMonth: 'August',
   bestMonthNum: 8,
   brightest: { name: 'Altair', mag: 0.76, ly: '17 ly', color: 'Warm white', temp: '7,670 K' },
   edges: [
    ['tarazed', 'altair'],
    ['altair', 'alshain'],
    ['tarazed', 'okab'],
    ['okab', 'delta-aql'],
    ['altair', 'delta-aql'],
    ['delta-aql', 'lambda-aql'],
    ['alshain', 'theta-aql'],
    ['delta-aql', 'theta-aql']
   ],
   art: [
    /* Sweeping eagle pinions from Okab through Altair to Theta */
    [[19.09, 13.9], [19.45, 13.8], [19.85, 8.9], [20.15, 4.2], [20.19, -0.8]],
    /* Tail feather arc */
    [[19.25, -4.5], [19.10, -4.9], [18.92, -3.6]]
   ],
   hop: 'Find bright Vega and Deneb high overhead, then scan southward for the third sparkling vertex of the Summer Triangle: Altair. You can always confirm Altair instantly because two neat companion stars, Tarazed and Alshain, flank it closely on either side.',
   myth: 'Across East Asia, Altair is the Herd Boy who waits across the silver river of the Milky Way to meet Vega, the Weaver Girl, once a year on the seventh night of the seventh lunar month when magpies form a bridge of wings. At only 17 light-years away, Altair is one of our closest bright stellar neighbors and spins a full turn in less than nine hours, flattening itself into a luminous celestial cushion.'
  },
  {
   id: 'draco',
   name: 'Draco',
   meaning: 'The Winding Dragon',
   season: 'Circumpolar (Summer Peak)',
   bestMonth: 'July',
   bestMonthNum: 7,
   brightest: { name: 'Eltanin', mag: 2.24, ly: '154 ly', color: 'Orange giant', temp: '3,930 K' },
   edges: [
    ['eltanin', 'rastaban'],
    ['rastaban', 'kuma'],
    ['kuma', 'grumium'],
    ['grumium', 'eltanin'],
    ['grumium', 'altais'],
    ['altais', 'aldhibah'],
    ['aldhibah', 'athebyne'],
    ['athebyne', 'thuban'],
    ['thuban', 'kappadra'],
    ['kappadra', 'giausar']
   ],
   art: [
    /* Dragon crest & snout horns off the trapezoid head */
    [[17.94, 51.5], [18.18, 49.5], [17.70, 49.8]],
    /* Coiling spine flourish near Thuban */
    [[16.40, 61.5], [15.20, 62.5], [14.07, 64.4]]
   ],
   hop: 'Look between the Big Dipper and Little Dipper: the Dragon\'s long tail threads right between the two bowls! Follow its winding spine around the Little Dipper until it curls into a sharp four-star diamond head (the Lozenge) right beside bright Vega.',
   myth: 'Draco guards the golden apples of the northern pole, never dipping below the horizon for northern stargazers. Nestled partway down his winding tail sits modest Thuban, which holds a royal secret: 4,600 years ago, when the Great Pyramid of Giza was built, Earth\'s axis pointed straight at Thuban, making the Dragon\'s scale the true North Star of the pharaohs.'
  },
  {
   id: 'auriga',
   name: 'Auriga',
   meaning: 'The Charioteer',
   season: 'Winter Sky',
   bestMonth: 'February',
   bestMonthNum: 2,
   brightest: { name: 'Capella', mag: 0.08, ly: '43 ly', color: 'Warm golden yellow', temp: '4,970 K' },
   edges: [
    ['capella', 'menkalinan'],
    ['menkalinan', 'mahasim'],
    ['mahasim', 'elnath'],
    ['elnath', 'hassaleh'],
    ['hassaleh', 'almaaz'],
    ['almaaz', 'capella']
   ],
   art: [
    /* Chariot wheel arc beneath the pentagon */
    [[5.15, 34.5], [5.44, 33.2], [5.75, 34.8]],
    /* Tiny shepherd's kids triangle beside Capella */
    [[5.28, 46.0], [5.03, 43.8], [5.15, 42.2], [5.28, 46.0]]
   ],
   hop: 'On crisp autumn and winter nights, look high overhead north of Orion for a blazing warm-gold star: Capella, the sixth brightest star in the entire night sky. Five bright stars around it sketch a clean, kite-like pentagon.',
   myth: 'Capella means "Little She-Goat" in Latin, and right beside her sits a tiny narrow triangle of three faint stars known for centuries as the Kids, cradled safely in the Charioteer\'s arm. Though Capella looks like a single warm golden beacon to our eyes, astronomers discovered it is actually a quadruple system: two bright yellow giant stars circling each other in tight embrace, shadowed by a distant pair of tiny red dwarfs.'
  },
  {
   id: 'bootes',
   name: 'Bootes',
   meaning: 'The Herdsman',
   season: 'Spring & Summer Sky',
   bestMonth: 'June',
   bestMonthNum: 6,
   brightest: { name: 'Arcturus', mag: -0.05, ly: '37 ly', color: 'Blazing amber-orange', temp: '4,286 K' },
   edges: [
    ['arcturus', 'muphrid'],
    ['arcturus', 'izar'],
    ['izar', 'delta-boo'],
    ['delta-boo', 'nekkar'],
    ['nekkar', 'seginus'],
    ['seginus', 'rho-boo'],
    ['rho-boo', 'arcturus']
   ],
   art: [
    /* Kite tail ribbons fluttering below Arcturus */
    [[14.26, 19.2], [14.32, 14.5], [14.12, 11.8]],
    [[14.26, 19.2], [14.58, 15.8]]
   ],
   hop: 'Follow the curve of the Big Dipper\'s handle right off the end: "Arc to Arcturus!" Your gaze will immediately strike the brightest star in the northern celestial hemisphere, glowing like an orange campfire ember at the tail of a tall kite.',
   myth: 'Known in antiquity as the Bear Guard because he paces forever behind Ursa Major, Bootes is anchored by Arcturus, a wanderer from outside our galaxy\'s usual star stream. While most nearby stars orbit smoothly in the Milky Way\'s flat disk, ancient Arcturus plunges steeply through our galactic neighborhood at over 120 kilometers per second, likely born in a smaller dwarf galaxy absorbed by the Milky Way billions of years ago.'
  },
  {
   id: 'canis-major',
   name: 'Canis Major',
   meaning: 'The Great Dog',
   season: 'Winter Sky',
   bestMonth: 'February',
   bestMonthNum: 2,
   brightest: { name: 'Sirius', mag: -1.46, ly: '8.6 ly', color: 'Brilliant diamond white', temp: '9,940 K' },
   edges: [
    ['sirius', 'mirzam'],
    ['sirius', 'muliphein'],
    ['sirius', 'wezen'],
    ['wezen', 'adhara'],
    ['adhara', 'furud'],
    ['wezen', 'aludra']
   ],
   art: [
    /* Loyal hound's raised ear & collar arc */
    [[6.75, -16.7], [6.90, -13.8], [7.06, -15.6]],
    /* Wagging tail curve past Aludra */
    [[7.40, -29.3], [7.68, -28.0], [7.82, -26.2]]
   ],
   hop: 'Find Orion\'s Belt in the winter southern sky and draw a straight line down and to the left. It points like an arrow directly at Sirius, the brightest star in the entire night sky, flashing blue, white, and red like a prism low above the trees.',
   myth: 'No star shines brighter from Earth than Sirius, the Dog Star, perched just 8.6 light-years away. In ancient Egypt, its first appearance in the pre-dawn summer sky heralded the annual flooding of the Nile and marked the opening of the calendar year. When Sirius hangs low near the winter horizon, turbulent layers of chilly air bend its intense light into sparkling rainbow flashes, fooling many highway travelers into thinking a plane is hovering overhead.'
  }
 ];
 /* Subtle Milky Way center spline in (raHours, decDeg) for visual context on the sky dome */
 const MILKY_WAY_SPLINE = [
  [18.0, -30], [18.5, -20], [19.0, -8], [19.6, 6], [20.2, 22], [20.7, 38],
  [21.6, 51], [23.0, 59], [0.8, 61], [2.4, 59], [3.8, 52], [4.9, 41],
  [5.8, 28], [6.4, 14], [6.9, -2], [7.4, -18], [8.0, -32]
 ];
 window.StarloomCatalog = {
  STARS: STARS,
  STAR_MAP: STAR_MAP,
  CONSTELLATIONS: CONSTELLATIONS,
  MILKY_WAY_SPLINE: MILKY_WAY_SPLINE
 };
})();
